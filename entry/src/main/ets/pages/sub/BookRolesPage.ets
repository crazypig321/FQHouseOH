/**
 * 本书角色页（听书页 → 分角色朗读 → 本书角色）：
 * 展示按书抽样识别出的角色画像（主名/别名/性别/重要度/证据引文），支持改名、
 * 编辑别名、切换性别、删除条目、重新识别、清除本书缓存、并入当前分角色方案
 * （角色音色先跟随旁白，逐个调音色在方案页完成）。
 */

import { CommonNav, titleBarOf } from '../../view/CommonNav';
import { TitleBarContentOptions, HdsNavigationMenuItemOptions } from '@kit.UIDesignKit';
import { common } from '@kit.AbilityKit';
import { BookRoleNavParams, ROUTE_VOICE_AI_RULES, VoiceAiRuleNavParams } from '../../model/FqNavModels';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { FqVoiceRuleStore } from '../../core/FqVoiceAiRules';
import { FqChapter } from '../../model/FqModels';
import { fqLoadBookChapterText } from '../../core/FqBookChapterText';
import {
  FqBookCastPick,
  FqBookRoleApplyOutcome,
  FqBookRoleCandidate,
  FqBookRoleProfile,
  FqBookRoleScanner,
  FqVoiceBookRoleStore,
  fqApplyBookRolesAndAssignAsync,
  fqForkCastForBook,
  fqPickBookCastTarget,
} from '../../core/FqVoiceBookRoles';
import { FqVoiceCast, FqVoiceCastStore } from '../../core/FqVoiceCast';
import { FqAppSettingsStore } from '../../core/FqAppSettingsStore';
import { fqAudioSession } from '../../core/FqAudioSession';
import { FqStoreBus, fqStoreBus } from '../../core/FqStoreBus';
import { FqCacheEmptyView } from '../../view/FqCacheCommon';
import { CommonLoading } from '../../view/CommonCom';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DialogManager } from '../../utils/DialogUtils';
import { appState } from '../../entryability/AppState';
import { FQ_TITLE_BAR_INSET } from '../../view/FqPageConst';

const TAG: string = 'BookRolesPage';

@ComponentV2
export struct BookRolesPage {
  private scroller: Scroller = new Scroller();
  /** store 版本总线（识别完成/编辑/删除后刷新）。 */
  @Local storeBus: FqStoreBus = fqStoreBus;
  @Local profile: FqBookRoleProfile | null = null;
  /** 手工编辑版本号（画像对象内部字段被原地修改，靠它驱动行重建）。 */
  @Local roleRev: number = 0;
  @Local scanning: boolean = false;
  @Local phaseText: string = '';
  private bookId: string = '';
  private bookTitle: string = '';
  private bookIntro: string = '';
  /** 识别用的目录章节与正文加载器（详情页带入，或听书会话同书时取会话目录）。 */
  private chapters: FqChapter[] = [];
  private loader: ((chapter: FqChapter) => Promise<string>) | null = null;
  private sourceKind: string = '';

  aboutToAppear(): void {
    FqVoiceRuleStore.init(getContext(this));
    this.bookId = BookRoleNavParams.bookId;
    this.bookTitle = BookRoleNavParams.bookTitle;
    this.chapters = BookRoleNavParams.chapters.slice();
    const legadoCtx = BookRoleNavParams.legadoTextCtx;
    this.loader = legadoCtx !== null
      ? (chapter: FqChapter): Promise<string> => legadoCtx.loadText(chapter)
      : null;
    this.sourceKind = BookRoleNavParams.sourceKind;
    this.bookIntro = BookRoleNavParams.bookIntro;
    BookRoleNavParams.bookIntro = '';
    const autoScan: boolean = BookRoleNavParams.autoScan;
    BookRoleNavParams.bookId = '';
    BookRoleNavParams.bookTitle = '';
    BookRoleNavParams.chapters = [];
    BookRoleNavParams.legadoTextCtx = null;
    BookRoleNavParams.sourceKind = '';
    BookRoleNavParams.autoScan = false;
    if (this.bookId.length === 0) {
      this.bookId = fqAudioSession.bookId;
      this.bookTitle = fqAudioSession.title;
    }
    if (this.chapters.length === 0 && fqAudioSession.bookId === this.bookId) {
      this.chapters = fqAudioSession.chapters.slice();
    }
    hilog.info(0x0001, TAG, 'enter book=%{public}s title=%{public}s chapters=%{public}d autoScan=%{public}s',
      this.bookId, this.bookTitle, this.chapters.length, autoScan ? 'yes' : 'no');
    this.refresh();
    if (autoScan && this.profile === null) {
      this.autoStartScan();
    }
  }

  /** 从详情页进入且无画像时自动开始识别（无需确认弹窗）。 */
  private autoStartScan(): void {
    if (FqBookRoleScanner.isScanning()) {
      this.toast('角色识别进行中，请稍候');
      return;
    }
    if (this.chapters.length === 0) {
      this.toast('本书暂无章节，无法识别角色');
      return;
    }
    if (FqVoiceCastStore.getAiConfig().mode === 'off') {
      this.toast('识别方式已关闭，请先在分角色朗读页把「识别方式」改为自动/端侧/在线');
      return;
    }
    if (fqAudioSession.isSpeakingNow()) {
      this.toast('请先暂停朗读，再识别本书角色');
      return;
    }
    this.runScan();
  }

  @Monitor('storeBus.bookRoleVersion')
  onRolesChanged(): void {
    this.refresh();
  }

  /** 离开本书角色页：中断进行中的识别，不在后台继续跑端侧模型。 */
  aboutToDisappear(): void {
    if (this.scanning) {
      FqBookRoleScanner.cancel();
      this.scanning = false;
      this.phaseText = '';
    }
  }

  private refresh(): void {
    this.profile = FqVoiceBookRoleStore.byBookId(this.bookId);
    if (this.bookTitle.trim().length === 0 && this.profile !== null) {
      this.bookTitle = this.profile.bookTitle;
    }
  }

  private roles(): FqBookRoleCandidate[] {
    const profile: FqBookRoleProfile | null = this.profile;
    return profile === null ? [] : profile.roles;
  }

  private genderText(gender: string): string {
    if (gender === 'male') {
      return '男';
    }
    if (gender === 'female') {
      return '女';
    }
    return '未定';
  }

  private roleModelText(model: string): string {
    if (model === 'llm-cloud') {
      return '在线识别';
    }
    if (model === 'llm-local') {
      return '端侧识别';
    }
    return '规则识别';
  }

  /** 目录标题（供识别跳过序/公告等非正文章）。 */
  private chapterTitles(): string[] {
    const titles: string[] = [];
    for (const chapter of this.chapters) {
      titles.push(chapter.title);
    }
    return titles;
  }

  private appliedCastText(): string {
    const profile: FqBookRoleProfile | null = this.profile;
    if (profile === null || profile.appliedCastId.length === 0) {
      return '';
    }
    const cast: FqVoiceCast | null = FqVoiceCastStore.byId(profile.appliedCastId);
    if (cast === null) {
      return '上次应用的方案已删除，再次应用会新建方案';
    }
    return `已应用到方案「${cast.name}」（再次应用会覆盖角色名与性别）`;
  }

  private subTitleText(): string {
    const profile: FqBookRoleProfile | null = this.profile;
    if (profile === null) {
      return this.bookTitle;
    }
    const name: string = this.bookTitle.trim().length > 0 ? this.bookTitle : profile.bookTitle;
    const analyzed: string = profile.analyzedChapters.length > 0
      ? ` · 已分析 ${profile.analyzedChapters.length} 章` : '';
    return `${name} · ${profile.roles.length} 个角色 · ${this.roleModelText(profile.model)}${analyzed}`;
  }

  private titleBar(): TitleBarContentOptions {
    const menus: Array<HdsNavigationMenuItemOptions> = [];
    menus.push({
      content: {
        icon: $r('sys.symbol.checkmark_clipboard'),
        label: '应用',
        action: (): void => {
          this.applyToCast();
        },
      },
    });
    menus.push({
      content: {
        icon: $r('sys.symbol.arrow_2_circlepath'),
        label: '重新识别',
        action: (): void => {
          this.startRescan();
        },
      },
    });
    menus.push({
      content: {
        icon: $r('sys.symbol.trash'),
        label: '清除缓存',
        action: (): void => {
          this.confirmRemove();
        },
      },
    });
    menus.push({
      content: {
        icon: $r('sys.symbol.doc_text'),
        label: 'AI规则',
        action: (): void => {
          VoiceAiRuleNavParams.bookId = this.bookId;
          VoiceAiRuleNavParams.bookTitle = this.bookTitle;
          NavPathUtils.push(ROUTE_VOICE_AI_RULES);
        },
      },
    });
    return titleBarOf('AI识别本书角色', this.subTitleText(), menus);
  }

  /** 应用：并入本书专属方案，并按角色性别自动分配音色（只填空位）。 */
  private applyToCast(): void {
    const profile: FqBookRoleProfile | null = this.profile;
    if (profile === null || profile.roles.length === 0) {
      this.toast('暂无角色可应用');
      return;
    }
    const title: string = this.bookTitle.trim().length > 0 ? this.bookTitle : profile.bookTitle;
    const pick: FqBookCastPick = fqPickBookCastTarget(profile, title);
    if (pick.cast === null) {
      this.toast('方案数量已达上限，请先删除不用的方案');
      return;
    }
    if (pick.sharedTitles.length > 0) {
      const shared: FqVoiceCast = pick.cast;
      DialogManager.ShowConfirm('方案已被其他书共用',
        `方案「${shared.name}」还被「${pick.sharedTitles.join('、')}」使用。为本书复制一份独立方案？`,
        '复制独立方案', (): void => {
          const forked: FqVoiceCast | null = fqForkCastForBook(shared, title);
          if (forked === null) {
            this.toast('方案数量已达上限，请先删除不用的方案');
            return;
          }
          this.confirmApply(profile, forked);
        },
        '继续共用', (): void => {
          this.confirmApply(profile, shared);
        });
      return;
    }
    this.confirmApply(profile, pick.cast);
  }

  /** 二次确认并写入方案。 */
  private confirmApply(profile: FqBookRoleProfile, cast: FqVoiceCast): void {
    DialogManager.ShowConfirm(`应用 ${profile.roles.length} 个角色`,
      `并入方案「${cast.name}」？方案里同名角色的名字与性别会按本页更新，音色按性别自动分配（手工配过的不动）。`,
      '应用',
      (): void => {
        void this.runApplyWithRules(profile, cast);
      });
  }

  /** 应用画像：并入角色后按「本书AI音色分配规则」或按性别自动分配音色。 */
  private async runApplyWithRules(profile: FqBookRoleProfile, cast: FqVoiceCast): Promise<void> {
    hilog.info(0x0001, TAG, 'apply start cast=%{public}s roles=%{public}d',
      cast.id, profile.roles.length);
    const outcome: FqBookRoleApplyOutcome =
      await fqApplyBookRolesAndAssignAsync(profile, cast, getContext(this));
    hilog.info(0x0001, TAG, 'apply done summary=%{public}s', outcome.summary);
    this.roleRev += 1;
    if (fqAudioSession.bookId === this.bookId
      && FqAppSettingsStore.getTtsCastId() !== cast.id) {
      fqAudioSession.selectTtsCast(cast.id);
    }
    this.toast(outcome.summary);
  }

  /** 重新识别（覆盖画像；用户手工改过的条目按同名保留名字/别名/性别）。 */
  private startRescan(): void {
    if (this.scanning || FqBookRoleScanner.isScanning()) {
      this.toast('角色识别进行中，请稍候');
      return;
    }
    if (this.chapters.length === 0) {
      this.toast('本书暂无章节，无法识别角色');
      return;
    }
    if (FqVoiceCastStore.getAiConfig().mode === 'off') {
      this.toast('识别方式已关闭，请先在分角色朗读页把「识别方式」改为自动/端侧/在线');
      return;
    }
    if (fqAudioSession.isSpeakingNow()) {
      // 端侧 4B 常驻内存大，与播放链路的识别会话并存会被系统内存回收杀进程
      this.toast('请先暂停朗读，再识别本书角色');
      return;
    }
    DialogManager.ShowConfirm('重新识别本书角色',
      '将补扫还没分析过的章节并更新角色；抽样章都扫过时会重新统计。你手工改过的角色会尽量保留。',
      '重新识别',
      (): void => {
        this.runScan();
      });
  }

  private runScan(): void {
    const context: common.Context = this.getUIContext().getHostContext() as common.Context;
    const title: string = this.bookTitle.trim().length > 0 ? this.bookTitle : fqAudioSession.title;
    const chapters: FqChapter[] = this.chapters;
    this.scanning = true;
    this.phaseText = '抽样章节';
    hilog.info(0x0001, TAG, 'scan start book=%{public}s chapters=%{public}d',
      this.bookId, chapters.length);
    FqBookRoleScanner.scan(context, this.bookId, title, chapters.length,
      (index: number): Promise<string> => {
        if (index < 0 || index >= chapters.length) {
          return Promise.resolve('');
        }
        return fqLoadBookChapterText(this.bookId, chapters[index], this.loader);
      },
      {
        onProgress: (phase: string, current: number, total: number): void => {
          this.phaseText = `${this.phaseLabel(phase)} ${current}/${total}`;
        },
      }, this.sourceKind, this.chapterTitles(), this.bookIntro)
      .then((profile: FqBookRoleProfile): void => {
        this.scanning = false;
        this.phaseText = '';
        this.profile = profile;
        this.roleRev += 1;
        hilog.info(0x0001, TAG, 'scan done model=%{public}s roles=%{public}d',
          profile.model, profile.roles.length);
        this.toast(profile.roles.length > 0
          ? `识别到 ${profile.roles.length} 个角色${this.roleFallbackHint(profile)}${this.roleSlowHint(profile)}`
          : '未识别到有对白的角色');
      })
      .catch((error: Error): void => {
        this.scanning = false;
        this.phaseText = '';
        hilog.error(0x0001, TAG, 'scan failed: %{public}s', `${error}`);
        if (error.message === '已取消识别') {
          // 用户已离开页面，不再打扰
          return;
        }
        const message: string = error.message.length > 0 ? error.message : '角色识别失败';
        this.toast(message);
      });
  }

  /** 慢设备提示（端侧识别耗时 ≥ 90s 时提示可切在线识别）。 */
  private roleSlowHint(profile: FqBookRoleProfile): string {
    if (profile.model !== 'llm-local' || profile.scanMs < 90000) {
      return '';
    }
    const sec: number = Math.round(profile.scanMs / 1000);
    return `（耗时约 ${sec}s，端侧较慢，可在分角色朗读页切换在线识别）`;
  }

  /** 识别方式降级说明（端侧模型未下载/在线未配置时退回规则识别，结果可能不全）。 */
  private roleFallbackHint(profile: FqBookRoleProfile): string {
    if (profile.model !== 'rule' || FqVoiceCastStore.getAiConfig().mode === 'off') {
      return '';
    }
    return '（端侧/在线识别不可用，本次为规则识别，结果可能不全）';
  }

  private phaseLabel(phase: string): string {    if (phase === 'sample') {
      return '抽样章节';
    }
    if (phase === 'cloud') {
      return '在线识别';
    }
    if (phase === 'local') {
      return '端侧识别';
    }
    return '规则提取';
  }

  private confirmRemove(): void {
    if (this.profile === null) {
      this.toast('本书暂无角色缓存');
      return;
    }
    DialogManager.ShowConfirm('清除本书角色缓存',
      '删除后需重新识别，已并入方案的角色不受影响。', '删除', (): void => {
        FqVoiceBookRoleStore.remove(this.bookId);
        this.profile = null;
        this.toast('已清除');
      });
  }

  /** 编辑主名（确认后再编辑别名）。 */
  private editName(candidate: FqBookRoleCandidate): void {
    DialogManager.InputTextField('编辑角色名', candidate.name, '角色主名', '用于匹配正文称呼',
      (value: string): void => {
        const name: string = value.trim();
        if (name.length === 0) {
          return;
        }
        candidate.name = name.substring(0, 12);
        this.editAliases(candidate);
      });
  }

  /** 编辑别名（分号分隔，可留空）。 */
  private editAliases(candidate: FqBookRoleCandidate): void {
    DialogManager.InputTextField('编辑别名', candidate.aliases.join(';'),
      '多个别名用分号分隔', '如：韩道友;韩兄', (value: string): void => {
        const aliases: string[] = [];
        const parts: string[] = value.split(/[;；]/);
        for (const part of parts) {
          const trimmed: string = part.trim();
          if (trimmed.length > 0 && trimmed !== candidate.name && aliases.indexOf(trimmed) < 0) {
            aliases.push(trimmed.substring(0, 12));
          }
        }
        candidate.aliases = aliases;
        this.persistEdit();
      });
  }

  /** 性别三态切换（男 → 女 → 未定）。 */
  private toggleGender(candidate: FqBookRoleCandidate): void {
    candidate.gender = candidate.gender === 'male' ? 'female'
      : (candidate.gender === 'female' ? 'unknown' : 'male');
    this.persistEdit();
  }

  private removeRole(candidate: FqBookRoleCandidate): void {
    DialogManager.ShowConfirm('删除角色', `删除「${candidate.name}」？`, '删除', (): void => {
      const profile: FqBookRoleProfile | null = this.profile;
      if (profile === null) {
        return;
      }
      const next: FqBookRoleCandidate[] = [];
      for (const item of profile.roles) {
        if (item !== candidate) {
          next.push(item);
        }
      }
      profile.roles = next;
      this.persistEdit();
    });
  }

  /** 落库手工修改（标记 editedByUser，重新识别时按同名保留）。 */
  private persistEdit(): void {
    const profile: FqBookRoleProfile | null = this.profile;
    if (profile === null) {
      return;
    }
    profile.editedByUser = true;
    FqVoiceBookRoleStore.put(profile);
    this.profile = profile;
    this.roleRev += 1;
  }

  private toast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message: message, duration: 1500 });
  }

  @Builder
  private RoleRow(candidate: FqBookRoleCandidate) {
    Row({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.person'))
        .fontSize(18)
        .fontColor([appState.accentColor])
      Column({ space: 3 }) {
        Text(candidate.name)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor(candidate.confidence <= 0.5
            ? $r('sys.color.font_tertiary') : $r('sys.color.font_primary'))
          .width('100%')
        if (candidate.aliases.length > 0) {
          Text(`别名：${candidate.aliases.join('、')}`)
            .fontSize(11.5)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontColor($r('sys.color.font_secondary'))
            .width('100%')
        }
        if (candidate.quote.length > 0) {
          Text(candidate.quote)
            .fontSize(11)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontColor($r('sys.color.font_tertiary'))
            .width('100%')
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      // 点击正文区改名（性别标签独立命中区，避免与改名点击互相抢占）
      .onClick((): void => {
        this.editName(candidate);
      })
      Column({ space: 4 }) {
        Text(this.genderText(candidate.gender))
          .fontSize(10.5)
          .fontColor($r('sys.color.font_secondary'))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(6)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .onClick((): void => {
            this.toggleGender(candidate);
          })
        Text(`对白 ${candidate.importance} 次`)
          .fontSize(10.5)
          .fontColor($r('sys.color.font_tertiary'))
        if (candidate.confidence <= 0.5) {
          Text('低置信')
            .fontSize(9.5)
            .fontColor($r('sys.color.font_tertiary'))
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .borderRadius(4)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
        }
        Text(`第 ${candidate.chapterIndex + 1} 章`)
          .fontSize(10.5)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .alignItems(HorizontalAlign.End)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .borderRadius(10)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .gesture(LongPressGesture().onAction((): void => {
      this.removeRole(candidate);
    }))
  }

  build() {
    CommonNav({
      titleBarOp: this.titleBar(),
      scroller: this.scroller,
      doubleTapToTop: true,
    }) {
      Stack({ alignContent: Alignment.Top }) {
        if (this.scanning) {
          Column({ space: 12 }) {
            CommonLoading({ sizeValue: 40 })
            Text(this.phaseText.length > 0 ? this.phaseText : '正在识别书中角色…')
              .fontSize(13)
              .fontColor($r('sys.color.font_secondary'))
          }
          .width('100%')
          .padding({ top: 140 })
          .alignItems(HorizontalAlign.Center)
        } else if (this.profile === null || this.roles().length === 0) {
          FqCacheEmptyView({
            icon: $r('sys.symbol.person'),
            tint: '#FF3B82F6',
            title: '还没有本书角色',
            subtitle: '回到听书页声音面板点「本书角色」即可抽样识别；识别结果可在此编辑后应用。',
          })
        } else {
          List({ space: 10, scroller: this.scroller }) {
            ListItem() {
              Column({ space: 4 }) {
                Text('识别结果来自抽样章节，可能有遗漏或误判；点角色可改名/别名，点性别标签切换，长按删除。')
                  .fontSize(11.5)
                  .lineHeight(17)
                  .fontColor($r('sys.color.font_secondary'))
                if (this.appliedCastText().length > 0) {
                  Text(this.appliedCastText())
                    .fontSize(11.5)
                    .fontColor(appState.accentColor)
                }
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding({ left: 4, right: 4, bottom: 2 })
            }
            ForEach(this.roles(), (candidate: FqBookRoleCandidate) => {
              ListItem() {
                this.RoleRow(candidate)
              }
            }, (candidate: FqBookRoleCandidate): string =>
              `${this.roleRev}_${candidate.name}_${candidate.aliases.join('|')}_${candidate.gender}`
              + `_${candidate.importance}`)
          }
          .width('100%')
          .height('100%')
          .padding({ left: 16, right: 16 })
          .contentStartOffset(appState.topRect + FQ_TITLE_BAR_INSET)
          .contentEndOffset(appState.bottomRect + 24)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
        }
      }
      .width('100%')
      .height('100%')
    }
  }
}
