/**
 * 听书页（对齐 fqapp audio_page.dart + audio_sections.dart + voice_settings_sheet.dart）。
 *
 * 播放会话为应用级单例（core/FqAudioSession）：页面 pop 不停播，重进续播。
 * 本页只做展示与操作转发：封面卡（章名/书名/切音色/开目录）/ 章节试读 /
 * 状态行 / 动作排（语速/书架/下载/章评/更多）/ 进度排 / 控制排（目录/上下章/
 * 播放暂停/定时）/ 音色区 + 边听边读 / 相关作品，半模态：声音设置/目录/
 * 倍速/定时/播放设置/试读全文/同步字幕/章评。
 */

import { promptAction, display, SymbolGlyphModifier } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { CommonNav, titleBarOf } from '../../view/CommonNav';
import { CommonSheet, FqSheetOptions } from '../../view/sheet/CommonSheet';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { FqCatalogSheet } from '../../view/sheet/FqCatalogSheet';
import { FqCommentSheet, fqCommentSheetHeightVp } from '../../view/sheet/FqCommentSheet';
import {
  fqPushBookOrDetail,
  ListenNavParams,
  ReaderNavParams,
  DetailNavParams,
  ROUTE_DETAIL,
  ROUTE_READER2,
  ROUTE_CACHED_AUDIO,
  ROUTE_TTS_SETTINGS,
  ROUTE_TTS_ENGINES,
  ROUTE_VOICE_CASTS,
  ROUTE_BOOK_ROLES,
  BookRoleNavParams,
} from '../../model/FqNavModels';
import { FqBackend } from '../../core/FqBackend';
import { fqAudioSession, FqChapterOpenOptions, FqTtsVoice } from '../../core/FqAudioSession';
import { FqLegadoAudioContext, FqLegadoReaderContext } from '../../core/FqLegadoReader';
import { FqLegadoMediaCache } from '../../core/FqLegadoMediaCache';
import { fqIsLegadoShelfId } from '../../core/FqLegadoShelf';
import { FqHttpTtsEngine, FQ_TTS_SYSTEM_ENGINE_ID } from '../../core/FqHttpTts';
import { FqTtsEngineStore } from '../../core/FqTtsEngineStore';
import { FqLlmModel, FQ_LLM_MODEL_QWEN3_4B } from '../../core/FqLlmModel';
import {
  FqAppSettingsStore,
  FQ_SLEEP_MODE_OFF,
  FQ_SLEEP_MODE_SESSION,
  FQ_SLEEP_MODE_GLOBAL,
} from '../../core/FqAppSettingsStore';
import { FqVoiceCast, FqVoiceCastStore } from '../../core/FqVoiceCast';
import {
  FqBookCastPick,
  FqBookRoleApplyOutcome,
  FqBookRoleProfile,
  FqBookRoleScanner,
  FqVoiceBookRoleStore,
  fqApplyBookRolesAndAssign,
  fqForkCastForBook,
  fqPickBookCastTarget,
} from '../../core/FqVoiceBookRoles';
import { CommonLoading } from '../../view/CommonCom';
import { DialogManager } from '../../utils/DialogUtils';
import { fqStoreBus, FqStoreBus } from '../../core/FqStoreBus';
import { FqAudioSource, FqAudioTone, FqRelatedWork, FqSubtitleTrack, fqSubtitleStartSec } from '../../model/FqAudioModels';
import { FqChapter, FqCacheTaskView } from '../../model/FqModels';
import { fqIsShuqiBookId, fqShuqiRawBookId } from '../../model/FqShuqiModels';
import { fqIsQimaoBookId, fqQimaoRawBookId } from '../../model/FqQimaoModels';
import { FqShelfItem, FqShelfStore } from '../../core/FqShelfStore';
import { FqShelfAdd } from '../../utils/FqShelfAdd';
import { fqFormatClock } from '../../utils/FqFormatUtils';
import { FQ_TITLE_BAR_INSET } from '../../view/FqPageConst';
import { FqLocalBookStore } from '../../core/FqLocalBookStore';
import { FqAudioCacheStore } from '../../core/FqAudioCacheStore';
import {
  fqAudioDownloader,
  FqAudioDownloader,
  FqAudioDownloadTask,
  AudioDownloadStatus,
} from '../../core/FqAudioDownloader';
import { FqCacheSheet } from '../../view/sheet/FqCacheSheet';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { appState } from '../../entryability/AppState';
import { FqColorUtils } from '../../utils/FqColorUtils';
import { FqContinueKit } from '../../utils/continue/FqContinueKit';
import { fqApplyImmersiveSystemBar } from '../../utils/FqImmersiveBar';
import { FqShareKit } from '../../utils/share/FqShareKit';
import { TitleBarContentOptions, HdsNavigationMenuItemOptions } from '@kit.UIDesignKit';

/** 播放倍速档（avPlayer 0.75 ~ 2）。 */
const FQ_RATES: number[] = [0.75, 1, 1.25, 1.5, 1.75, 2];

/** 定时分钟档（对齐 fqapp -1/15/30/60）。 */
const FQ_SLEEP_MINUTES: number[] = [15, 30, 60];

/** 音色条分角色朗读 chip id 前缀（与引擎/系统音色 id 区分）。 */
const FQ_TTS_CAST_CHIP_PREFIX: string = 'cast:';

/** 定时关闭生效方式菜单锚点 id。 */
const FQ_LISTEN_SLEEP_MODE_ANCHOR: string = 'fq-listen-sleep-mode';

/** 听书页半模态种类（单 bindSheet 内切换内容，规避同节点多 bindSheet 互斥闪关）。 */
enum FqListenSheetKind {
  none = 0,
  voices = 1,
  catalog = 2,
  rates = 3,
  sleep = 4,
  more = 5,
  excerpt = 6,
  comments = 7,
}

/** 屏高比例（vp）：Sheet 高度用，异常回退 600。 */
function fqRatioScreenHeightVp(ratio: number): number {
  const displayData: display.Display = display.getDefaultDisplaySync();
  const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
  const screenHeight: number = appState.screenHeight > 0 ? appState.screenHeight : displayData.height;
  const height: number = Math.round((screenHeight / density) * ratio);
  return height > 0 ? height : 600;
}

@ComponentV2
export struct ListenPage {
  @Local seekPreview: number = -1;
  /** 离线朗读章内拖动预览（0~1）。 */
  @Local ttsSeekPreview: number = -1;
  /** 当前半模态种类（内容与高度选择器）。 */
  @Local activeSheet: FqListenSheetKind = FqListenSheetKind.none;
  /** bindSheet 显隐（独立于 activeSheet：关闭时内容保留至关闭动画结束，避免标题栏事件内同步改 isShow 被框架丢弃）。 */
  @Local sheetVisible: boolean = false;
  /** 关闭令牌：新开/新关使旧的延迟关闭失效。 */
  private sheetCloseToken: number = 0;
  @Local catalogOpenToken: number = 0;
  /** 章评打开令牌：每次打开 +1（公共 FqCommentSheet 据此重拉当前章章评）。 */
  @Local commentsOpenToken: number = 0;
  /** 离线缓存 sheet（独立宿主节点，规避与主 bindSheet 同节点互斥闪关）。 */
  @Local cacheSheetVisible: boolean = false;
  private cacheCloseToken: number = 0;
  /** 缓存 sheet 打开令牌（FqCacheSheet 据此重置勾选并定位当前章）。 */
  @Local cacheOpenToken: number = 0;
  /** 当前书 + 音色已缓存章节集合（打开 sheet 时刷新）。 */
  @Local cacheDownloadedIds: Set<string> = new Set<string>();
  /** 音频下载器单例（@Trace taskList 驱动缓存格任务态实时刷新）。 */
  @Local dl: FqAudioDownloader = fqAudioDownloader;
  /** 书架态刷新令牌（toggle 后驱动 @Computed 重算）。 */
  @Local shelfRefresh: number = 0;
  private scroller: Scroller = new Scroller();
  /** 音色条横向列表滚动器（定位选中项）。 */
  private toneChipScroller: Scroller = new Scroller();
  /** store 版本总线（分角色方案增删改/选中变化驱动声音面板刷新）。 */
  @Local storeBus: FqStoreBus = fqStoreBus;
  /** AI 识别角标闪烁透明度（识别中由无限交替动画驱动，空闲不绑定）。 */
  @Local aiBadgeOpacity: number = 1;
  /** 书源听书上下文（详情页注入；非空即外部音源模式）。 */
  private legadoCtx: FqLegadoAudioContext | null = null;
  /** 书源小说朗读上下文（详情页/阅读页注入；非空走离线朗读/TTS/分角色朗读）。 */
  private legadoTextCtx: FqLegadoReaderContext | null = null;
  /** 本书角色识别进行中（入口行显示进度并禁用重复触发）。 */
  @Local roleScanning: boolean = false;
  /** 本书角色识别进度文案（抽样 2/4、端侧识别 1/2）。 */
  @Local roleProgress: string = '';

  aboutToAppear(): void {
    FqShelfStore.init(getContext(this));
    // 书源听书上下文（详情页注入）：有则目录预载 + 外部音源提供者（跳过音色/字幕/在线装饰）
    this.legadoCtx = ListenNavParams.legadoCtx;
    ListenNavParams.legadoCtx = null;
    if (this.legadoCtx !== null) {
      const ctx: FqLegadoAudioContext = this.legadoCtx;
      fqAudioSession.setExternalSourceProvider(
        (itemId: string): Promise<FqAudioSource> => this.loadLegadoAudioSource(ctx, itemId));
    } else {
      fqAudioSession.setExternalSourceProvider(null);
    }
    // 书源小说朗读上下文（详情页/阅读页注入）：正文走书源端点，系统 TTS/httpTTS/分角色朗读通用
    this.legadoTextCtx = ListenNavParams.legadoTextCtx;
    ListenNavParams.legadoTextCtx = null;
    if (this.legadoTextCtx !== null) {
      const textCtx: FqLegadoReaderContext = this.legadoTextCtx;
      fqAudioSession.setTtsTextProvider(
        (chapter: FqChapter): Promise<string> => textCtx.loadText(chapter));
    } else {
      fqAudioSession.setTtsTextProvider(null);
    }
    // 详情/阅读目录点击定位章节（-1 跟随会话/历史）：会话就绪后跳播对应章并复位参数
    const startChapter: number = ListenNavParams.chapterIndex;
    // 阅读页带入的当前段原文：拉章节字幕匹配起播秒（失败/无命中回退章首）
    const startCueText: string = ListenNavParams.startCueText;
    ListenNavParams.startCueText = '';
    // 分享链接定位秒（-1 未携带）：起播章内位置
    const startPositionSec: number = ListenNavParams.startPositionSec > 0
      ? ListenNavParams.startPositionSec : 0;
    ListenNavParams.startPositionSec = -1;
    // 预览模式（分享「保持我的进度」）：本次收听不写收听历史
    const previewNoSave: boolean = ListenNavParams.previewNoSave;
    ListenNavParams.previewNoSave = false;
    const navIntro: string = ListenNavParams.intro;
    ListenNavParams.intro = '';
    if (navIntro.length > 0) {
      fqAudioSession.bookIntro = navIntro;
    }
    fqAudioSession.open(ListenNavParams.bookId, ListenNavParams.tab,
      ListenNavParams.title, ListenNavParams.cover, ListenNavParams.chapters, startChapter)
      .then(async (): Promise<void> => {
        ListenNavParams.chapterIndex = -1;
        fqAudioSession.noPersist = previewNoSave;
        if (fqAudioSession.ttsMode) {
          // 离线朗读：目录定位按朗读模式续读，原文 cue 字符定位（装载中自动延后）
          if (startChapter >= 0 && startChapter < fqAudioSession.chapters.length) {
            fqAudioSession.openChapter(startChapter,
              new FqChapterOpenOptions(fqAudioSession.requestedToneId, 0, true, false, true));
          }
          if (startCueText.trim().length > 0) {
            fqAudioSession.seekTtsByText(startCueText);
          }
          return;
        }
        if (startChapter >= 0 && startChapter < fqAudioSession.chapters.length) {
          // 分享定位秒兜底，分享 cue 锚点命中（>0）时覆写
          let positionSec: number = startPositionSec;
          if (startCueText.trim().length > 0) {
            try {
              let track: FqSubtitleTrack = await FqBackend.get().chapterTimeline(
                fqAudioSession.chapters[startChapter].itemId, fqAudioSession.requestedToneId);
              let matched: number = fqSubtitleStartSec(track, startCueText);
              if (matched <= 0 && track.isEmpty
                && fqAudioSession.toneId !== fqAudioSession.requestedToneId) {
                // 所选音色本章无字幕（音色回退书）：按实际播放音色重取字幕定位，
                // 否则段落到秒的映射恒为 0，起播退回章首
                track = await FqBackend.get().chapterTimeline(
                  fqAudioSession.chapters[startChapter].itemId, fqAudioSession.toneId);
                matched = fqSubtitleStartSec(track, startCueText);
              }
              if (matched > 0) {
                positionSec = matched;
              }
            } catch (error) {
              // 字幕拉取失败：回退分享定位秒/章首起播
            }
          }
          fqAudioSession.openChapter(startChapter,
            new FqChapterOpenOptions(fqAudioSession.requestedToneId, positionSec, true, false));
        }
      });
  }

  /** 退出听书页：中断进行中的本书角色识别，不在后台继续跑端侧模型。 */
  aboutToDisappear(): void {
    if (this.roleScanning) {
      FqBookRoleScanner.cancel();
      this.roleScanning = false;
      this.roleProgress = '';
    }
  }

  /** 进入/回到听书页时确保系统状态栏可见：沉浸阅读页隐藏状态栏（topRect 塌为 0）
   *  期间经播控球 push 进本页，无人恢复状态栏，页面顶部不再避让状态栏/摄像头区；
   *  此处代际守卫重显状态栏，避让区恢复（topRect 回升）后标题栏与内容重新避让。 */
  private ensureStatusBarShown(): void {
    fqApplyImmersiveSystemBar(true);
  }

  /** 书源听书取源：已缓存音频直读本地文件；否则取直链并在后台落盘缓存
   *  （下次直读本地，接入听书缓存管理；失败静默不阻断在线播放）。 */
  private async loadLegadoAudioSource(ctx: FqLegadoAudioContext, itemId: string): Promise<FqAudioSource> {
    const bookId: string = fqAudioSession.bookId;
    const cached: string | null = FqLegadoMediaCache.cachedAudioFile(bookId, itemId);
    if (cached !== null) {
      return new FqAudioSource(itemId, `file://${cached}`, '', 0);
    }
    const source: FqAudioSource = await ctx.loadAudioSource(itemId);
    let title: string = '';
    let index: number = 0;
    for (let i: number = 0; i < fqAudioSession.chapters.length; i++) {
      if (fqAudioSession.chapters[i].itemId === itemId) {
        title = fqAudioSession.chapters[i].title;
        index = i + 1;
        break;
      }
    }
    FqLegadoMediaCache.cacheAudio(bookId, itemId, title, fqAudioSession.title,
      fqAudioSession.cover, index, source.url);
    return source;
  }

  /** 当前书是否在书架（依赖 bookId 与刷新令牌）。 */
  @Computed
  get inShelf(): boolean {
    const tick: number = this.shelfRefresh;
    return tick >= 0 && FqShelfStore.contains(fqAudioSession.bookId);
  }

  /** 仅离线朗读/外部音源来源（本地导入书 / 书旗 / 七猫 / 书源听书前）：无在线音源装饰/书架/下载/章评。 */
  @Computed
  get ttsOnly(): boolean {
    return FqLocalBookStore.isLocalBookId(fqAudioSession.bookId)
      || fqIsShuqiBookId(fqAudioSession.bookId)
      || fqIsQimaoBookId(fqAudioSession.bookId)
      || fqIsLegadoShelfId(fqAudioSession.bookId);
  }

  /** 播放中（控制排图标）。 */
  @Computed
  get playing(): boolean {
    return fqAudioSession.wantPlay && !fqAudioSession.completed;
  }

  /** 进度排显示值（拖动预览优先）。 */
  @Computed
  get displayPositionSec(): number {
    return this.seekPreview >= 0 ? this.seekPreview : fqAudioSession.positionSec;
  }

  /** 标题栏：收藏（一键加入/移出书架）+ 分享菜单（链接直达；本地导入书改分享正文文件）+ 流转接续。 */
  private buildTitleBar(): TitleBarContentOptions {
    const menus: Array<HdsNavigationMenuItemOptions> = [{
      content: {
        // 已在书架时 checkmark 实心 + 主题色高亮（fontSize 显式 24 与 HDS 菜单图标一致，避免首帧 16fp 偏小）
        icon: this.inShelf
          ? new SymbolGlyphModifier($r('sys.symbol.bookshelf_badge_checkmark_fill'))
            .fontColor([appState.accentColor]).fontSize(24)
          : $r('sys.symbol.bookshelf_badge_plus'),
        // label 恒为「收藏」：HDS 菜单项挂载后冻结，动态文案会停在挂载期值误导操作；
        // 在架状态由挂载期图标初态 + toggle toast 反馈
        label: '收藏',
        action: (): void => {
          this.toggleShelf();
        },
      },
    }];
    if (FqShareKit.isShareableId(fqAudioSession.bookId)) {
      menus.push({
        content: {
          icon: $r('sys.symbol.share'),
          label: '分享',
          action: (): void => {
            FqShareKit.shareListen();
          },
        },
      });
    }
    menus.push({
      content: {
        icon: $r('sys.symbol.superdevice'),
        label: '流转',
        action: (): void => {
          FqContinueKit.startInAppContinuation();
        },
      },
    });
    return titleBarOf('听书', undefined, menus);
  }

  build() {
    CommonNav({
      titleBarOp: this.buildTitleBar(),
      scroller: this.scroller,
      showPlaybackBall: false,
      onShown: (): void => {
        this.ensureStatusBarShown();
      },
    }) {
      Scroll(this.scroller) {
        Column() {
          // 离线缓存 sheet 常驻宿主：bindSheet 挂零尺寸节点（置顶保持在视口内），
          // 规避与 Scroll 上的主 bindSheet 同节点互斥闪关
          Column()
            .width(1)
            .height(1)
            .hitTestBehavior(HitTestMode.None)
            .bindSheet(this.cacheSheetVisible, this.CacheSheetBuilder(),
              FqSheetOptions((): void => {
                this.closeCacheSheet();
              }, fqRatioScreenHeightVp(0.75)))

          this.CoverCard()
          this.ExcerptBlock()
          this.StatusLine()
          this.ActionRow()
          this.ProgressRow()
          this.TransportRow()
          this.ToneSection()
        //  this.RelatedRow()
        }
        .constraintSize({ maxWidth: 560 })
        .width('100%')
        .padding({
            top: appState.topRect + FQ_TITLE_BAR_INSET,
          bottom: appState.bottomRect + 24,
        })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .bindSheet(this.sheetVisible, this.ActiveSheetBuilder(),
        FqSheetOptions((): void => {
          this.closeSheet();
        }, this.sheetHeight()))
    }
  }

  // ---------------------------------------------------------------------------
  // 主内容
  // ---------------------------------------------------------------------------

  /** 封面卡：章名 + 书名贴底，整卡开目录，右上角切音色。 */
  @Builder
  private CoverCard() {
    Column() {
      Stack({ alignContent: Alignment.Bottom }) {
        Image(fqAudioSession.cover)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .autoResize(true)
          .backgroundColor($r('sys.color.comp_background_secondary'))
          .draggable(false)
        Column() {
          Blank()
        }
        .width('100%')
        .height(150)
        .linearGradient({
          angle: 180,
          colors: [['rgba(0,0,0,0)', 0.0], ['rgba(0,0,0,0.72)', 1.0]],
        })
        Column() {
          Blank()
          Text(fqAudioSession.chapter !== null ? fqAudioSession.chapter.title : '')
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
            .lineHeight(19.5)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 14, right: 14, bottom: 4 })

          Row() {
            Text(fqAudioSession.title)
              .fontSize(12.5)
              .fontColor(Color.White)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(13)
              .fontColor(['rgba(255,255,255,0.7)'])
          }
          .width('100%')
          .height(35)
          .padding({ left: 14, right: 14 })
          .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.4))
          .onClick((): void => {
            this.openDetailFromTitle();
          })
        }
        .width('100%')
        .height('100%')
        .alignItems(HorizontalAlign.Start)

        // 切音色按钮：直接 TOP_END 定位（不包全尺寸容器，透明容器会拦截命中测试，
        // 之前把书名行的点击全抢去冒泡成开目录）
        Row() {
          SymbolGlyph($r('sys.symbol.waveform_headphones'))
            .fontSize(14)
            .fontColor([Color.White])
        }
        .width(26)
        .height(26)
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(0,0,0,0.28)')
        .borderRadius(13)
        .layoutGravity(LocalizedAlignment.TOP_END)
        .margin({ top: 8, right: 8 })
        .onClick((): void => {
          this.openVoices();
        })

        // AI 说话人识别角标（左上角）：识别中闪烁主题色，空闲白色常显
        Row() {
          if (fqAudioSession.ttsAiRunning.length > 0) {
            SymbolGlyph(fqAudioSession.ttsAiRunning === 'llm'
              ? $r('sys.symbol.wand_and_stars') : $r('sys.symbol.AI_wand_stars_and_cloud'))
              .fontSize(14)
              .fontColor([appState.accentColor])
              .opacity(this.aiBadgeOpacity)
              .onAppear((): void => {
                this.getUIContext().animateTo({
                  duration: 500,
                  curve: Curve.EaseInOut,
                  iterations: -1,
                  playMode: PlayMode.Alternate,
                }, (): void => {
                  this.aiBadgeOpacity = 0.2;
                });
              })
          } else {
            SymbolGlyph($r('sys.symbol.wand_and_stars'))
              .fontSize(14)
              .fontColor([Color.White])
          }
        }
        .width(26)
        .height(26)
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(0,0,0,0.28)')
        .borderRadius(13)
        .layoutGravity(LocalizedAlignment.TOP_START)
        .margin({ top: 8, left: 8 })
      }
      .width('100%')
      .aspectRatio(0.75)
      .constraintSize({ maxWidth: 293 })
      .borderRadius(10)
      .clip(true)
      .onClick((): void => {
        this.openCatalog();
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 16, right: 16, top: 10 })
  }

  /** 封面底部书名行点击：覆盖进入本书详情页（听书页跳转一律 replace 不叠栈；
   *  本地导入书无详情不响应；书旗/七猫剥前缀走对应详情链路；
   *  栈顶下一层已是同书详情页时直接返回，避免重复压栈）。 */
  private openDetailFromTitle(): void {
    if (FqLocalBookStore.isLocalBookId(fqAudioSession.bookId)) {
      return;
    }
    const shuqi: boolean = fqIsShuqiBookId(fqAudioSession.bookId);
    const qimao: boolean = fqIsQimaoBookId(fqAudioSession.bookId);
    const legado: boolean = fqIsLegadoShelfId(fqAudioSession.bookId);
    const detailId: string = shuqi ? fqShuqiRawBookId(fqAudioSession.bookId)
      : qimao ? fqQimaoRawBookId(fqAudioSession.bookId) : fqAudioSession.bookId;
    const names: string[] = appState.pageInfos.getAllPathName();
    if (names.length >= 2 && names[names.length - 2] === ROUTE_DETAIL && DetailNavParams.id === detailId) {
      NavPathUtils.pop();
      return;
    }
    DetailNavParams.id = detailId;
    DetailNavParams.kind = shuqi || qimao ? 'book'
      : (fqAudioSession.tab === '听书' ? 'audio' : 'book');
    DetailNavParams.title = fqAudioSession.title;
    DetailNavParams.cover = fqAudioSession.cover;
    DetailNavParams.shuqi = shuqi;
    DetailNavParams.qimao = qimao;
    DetailNavParams.legado = legado;
    NavPathUtils.replace(ROUTE_DETAIL);
  }

  /** 章节试读（两行，点击看全文）。 */
  @Builder
  private ExcerptBlock() {
    if (fqAudioSession.excerpt.length > 0) {
      Text(fqAudioSession.excerpt)
        .fontSize(15)
        .lineHeight(22.5)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .padding({ left: 20, right: 20, top: 12 })
        .alignSelf(ItemAlign.Start)
        .onClick((): void => {
          this.openSheet(FqListenSheetKind.excerpt);
        })
    }
  }

  /** 状态行：错误（带重试）/ 加载中 / 播完 / 播放 / 暂停。 */
  @Builder
  private StatusLine() {
    Column({ space: 6 }) {
      if (fqAudioSession.errorMessage.length > 0) {
        Text(fqAudioSession.errorMessage)
          .fontSize(12.5)
          .fontColor($r('sys.color.font_secondary'))
          .textAlign(TextAlign.Center)
        Button('重试')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .backgroundColor(appState.accentColor)
          .padding({ left: 16, right: 16, top: 5, bottom: 5 })
          .onClick((): void => {
            fqAudioSession.openChapter(fqAudioSession.index,
              new FqChapterOpenOptions(fqAudioSession.requestedToneId, fqAudioSession.positionSec, true, false));
          })
      } else if (fqAudioSession.loading) {
        Row({ space: 8 }) {
          LoadingProgress()
            .width(13)
            .height(13)
            .color(appState.accentColor)
          Text(fqAudioSession.ttsMode ? '正在加载正文…' : '正在加载音频…')
            .fontSize(12.5)
            .fontColor($r('sys.color.font_secondary'))
        }
      } else if (fqAudioSession.completed) {
        Text(fqAudioSession.ttsMode ? '本章已朗读完' : '本章已播完')
          .fontSize(12.5)
          .fontColor($r('sys.color.font_secondary'))
      } else if (fqAudioSession.wantPlay) {
        Text(fqAudioSession.ttsMode ? '正在朗读' : '正在播放')
          .fontSize(12.5)
          .fontColor($r('sys.color.font_secondary'))
      } else {
        Text('已暂停')
          .fontSize(12.5)
          .fontColor($r('sys.color.font_secondary'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({ top: 8, left: 20, right: 20 })
  }

  /** 动作排单键。 */
  @Builder
  private ActionItem(icon: Resource, label: string, active: boolean, onTap: () => void) {
    Column({ space: 5 }) {
      SymbolGlyph(icon)
        .fontSize(21)
        .fontColor([active ? appState.accentColor : $r('sys.color.font_primary')])
      Text(label)
        .fontSize(11)
        .maxLines(1)
        .fontColor(active ? appState.accentColor : $r('sys.color.font_secondary'))
    }
    .layoutWeight(1)
    .padding({ top: 8, bottom: 8 })
    .onClick((): void => {
      onTap();
    })
  }

  /** 书架动作键（图标/文案随 inShelf 实时刷新，不走按值传参）。 */
  @Builder
  private ShelfActionItem() {
    Column({ space: 5 }) {
      SymbolGlyph(this.inShelf ? $r('sys.symbol.bookshelf_badge_checkmark_fill')
        : $r('sys.symbol.bookshelf_badge_plus'))
        .fontSize(21)
        .fontColor([this.inShelf ? appState.accentColor : $r('sys.color.font_primary')])
      Text(this.inShelf ? '已在书架' : '加入书架')
        .fontSize(11)
        .maxLines(1)
        .fontColor(this.inShelf ? appState.accentColor : $r('sys.color.font_secondary'))
    }
    .layoutWeight(1)
    .padding({ top: 8, bottom: 8 })
    .onClick((): void => {
      this.toggleShelf();
    })
  }

  /** 动作排：语速 / 书架 / 下载 / 章评 / 更多（本地书/书旗：语速 / 更多）。 */
  @Builder
  private ActionRow() {
    Row() {
      this.ActionItem($r('sys.symbol.timer'), '语速', false, (): void => {
        this.openSheet(FqListenSheetKind.rates);
      })
      if (!this.ttsOnly) {
        this.ShelfActionItem()
        this.ActionItem($r('sys.symbol.download'), '下载', false, (): void => {
          this.openCacheSheet();
        })
        this.ActionItem($r('sys.symbol.message'), '章评', false, (): void => {
          this.commentsOpenToken += 1;
          this.openSheet(FqListenSheetKind.comments);
        })
      }
      this.ActionItem($r('sys.symbol.ellipsis_circle'), '更多', false, (): void => {
        this.openSheet(FqListenSheetKind.more);
      })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8 })
  }

  /** 进度排：离线朗读（本章字符比）/ 在线（-15s 拖动条 +15s）。 */
  @Builder
  private ProgressRow() {
    if (fqAudioSession.ttsMode) {
      Column({ space: 2 }) {
        Slider({
          value: this.ttsSeekPreview >= 0 ? this.ttsSeekPreview : fqAudioSession.ttsProgress,
          min: 0,
          max: 1,
          step: 0.01,
        })
          .trackThickness(3)
          .blockSize({ width: 14, height: 14 })
          .selectedColor(appState.accentColor)
          .trackColor($r('sys.color.comp_divider'))
          .blockColor(appState.accentColor)
          .onChange((value: number, mode: SliderChangeMode): void => {
            if (mode === SliderChangeMode.End) {
              this.ttsSeekPreview = -1;
              fqAudioSession.seekTts(value);
            } else {
              this.ttsSeekPreview = value;
            }
          })
        Text(`本章 ${Math.round((this.ttsSeekPreview >= 0
          ? this.ttsSeekPreview : fqAudioSession.ttsProgress) * 100)}%`)
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 12 })
      .alignItems(HorizontalAlign.Center)
    } else {
      Column({ space: 2 }) {
        Row() {
          Text('-15s')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_secondary'))
            .padding({ left: 8, right: 8, top: 10, bottom: 10 })
            .onClick((): void => {
              fqAudioSession.seekTo(fqAudioSession.positionSec - 15);
            })
          Slider({
            value: this.displayPositionSec,
            min: 0,
            max: fqAudioSession.durationSec > 0 ? fqAudioSession.durationSec : 1,
            step: 1,
          })
            .layoutWeight(1)
            .trackThickness(3)
            .blockSize({ width: 14, height: 14 })
            .selectedColor(appState.accentColor)
            .trackColor($r('sys.color.comp_divider'))
            .blockColor(appState.accentColor)
            .enabled(fqAudioSession.durationSec > 0)
            .onChange((value: number, mode: SliderChangeMode): void => {
              if (mode === SliderChangeMode.End) {
                this.seekPreview = -1;
                fqAudioSession.seekTo(value);
              } else {
                this.seekPreview = value;
              }
            })
          Text('+15s')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_secondary'))
            .padding({ left: 8, right: 8, top: 10, bottom: 10 })
            .onClick((): void => {
              fqAudioSession.seekTo(fqAudioSession.positionSec + 15);
            })
        }
        .width('100%')
        Text(`${fqFormatClock(this.displayPositionSec)}/${fqFormatClock(fqAudioSession.durationSec)}`)
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 12 })
      .alignItems(HorizontalAlign.Center)
    }
  }

  /** 控制排单键。 */
  @Builder
  private TransportItem(icon: Resource, label: string, active: boolean, enabled: boolean,
    onTap: () => void) {
    Column({ space: 2 }) {
      SymbolGlyph(icon)
        .fontSize(26)
        .fontColor([active ? appState.accentColor : $r('sys.color.font_primary')])
    }
    .padding({ left: 16, right: 16, top: 8, bottom: 8 })
    .opacity(enabled ? 1 : 0.3)
    .onClick((): void => {
      if (enabled) {
        onTap();
      }
    })
    .accessibilityText(label)
  }

  /** 控制排：目录 / 上一章 / 播放暂停 / 下一章 / 定时。 */
  @Builder
  private TransportRow() {
    Row({ space: 0 }) {
      this.TransportItem($r('sys.symbol.list_bullet'), '目录', false, true, (): void => {
        this.openCatalog();
      })
      this.TransportItem($r('sys.symbol.backward_end_fill'), '上一章', false,
        fqAudioSession.index > 0, (): void => {
          fqAudioSession.previous();
        })
      SymbolGlyph(this.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
        .fontSize(38)
        .fontColor([$r('sys.color.font_primary')])
        .padding(11)
        .onClick((): void => {
          fqAudioSession.togglePlayPause();
        })
        .accessibilityText(this.playing ? '暂停' : '播放')
      this.TransportItem($r('sys.symbol.forward_end_fill'), '下一章', false,
        fqAudioSession.hasNextChapter, (): void => {
          fqAudioSession.next();
        })
      this.TransportItem($r('sys.symbol.stopwatch_1'), '定时', fqAudioSession.sleepActive, true,
        (): void => {
          this.openSheet(FqListenSheetKind.sleep);
        })
    }
    .width('100%')
    .justifyContent(FlexAlign.SpaceEvenly)
    .padding({ top: 6 })
  }

  /** 音色条（选中优先）。 */
  @Builder
  private ToneChip(tone: FqAudioTone) {
    Column({ space: 4 }) {
      Text(tone.title)
        .fontSize(12.5)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .fontColor(this.toneChipSelected(tone) ? appState.accentColor : $r('sys.color.font_primary'))
      if (tone.description.length > 0) {
        Text(tone.description)
          .fontSize(11)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor($r('sys.color.font_secondary'))
      }
    }
    .alignItems(HorizontalAlign.Start)
    .justifyContent(FlexAlign.Center)
    .constraintSize({ minWidth: 96, maxWidth: 120 })
    .height('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .borderRadius(10)
    .backgroundColor(this.toneChipSelected(tone) ? FqColorUtils.withOpacity(appState.accentColor, 0.1)
      : $r('sys.color.comp_background_list_card'))
    .border({
      width: this.toneChipSelected(tone) ? 1.2 : 0,
      color: this.toneChipSelected(tone) ? FqColorUtils.withOpacity(appState.accentColor, 0.32) : Color.Transparent,
    })
    .onClick((): void => {
      if (fqAudioSession.ttsMode) {
        if (tone.id.startsWith(FQ_TTS_CAST_CHIP_PREFIX)) {
          // 分角色朗读 chip 已是当前模式：再点无动作（与方案行一致）
          return;
        }
        if (this.activeCastChip() !== null
          || this.activeTtsEngineId() !== FQ_TTS_SYSTEM_ENGINE_ID) {
          // 音色条与声音面板三模式互斥：点选引擎 chip 自动关闭分角色朗读
          if (FqAppSettingsStore.getTtsCastId().length > 0) {
            this.pickCast('');
          }
          fqAudioSession.selectTtsEngine(tone.id);
        } else {
          this.onTtsVoiceChipTap(Number(tone.id));
        }
      } else if (fqAudioSession.hasFixedTone) {
        fqAudioSession.selectNarrator(tone);
      } else {
        fqAudioSession.selectTone(tone);
      }
      this.scrollToneChipsToSelected();
    })
    .accessibilityText(`选择音色 ${tone.title}`)
  }

  /** 音色区：左音色卡 + 右边听边读卡。 */
  @Builder
  private ToneSection() {
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Row({ space: 4 }) {
          Text(fqAudioSession.ttsMode
            ? (this.activeCastChip() !== null ? '分角色朗读' : '文字朗读')
            : (fqAudioSession.hasFixedTone ? '真人讲书' : '智能朗读'))
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(13)
            .fontColor([$r('sys.color.font_secondary')])
        }
        .padding({ left: 8, right: 8 })

        if (this.toneChips().length === 0) {
          Text('暂无可选音色')
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .padding({ left: 8 })
            .layoutWeight(1)
        } else {
          List({ space: 6, scroller: this.toneChipScroller }) {
            ForEach(this.toneChips(), (tone: FqAudioTone) => {
              ListItem(){
                this.ToneChip(tone)
              }
            }, (tone: FqAudioTone) => tone.id)
          }
          .height('100%')
          .padding({ left: 8, right: 8 })
          .listDirection(Axis.Horizontal)
          .scrollBar(BarState.Off)
          .layoutWeight(1)
          .onAppear((): void => {
            this.scrollToneChipsToSelected();
          })
        }
      }
      .layoutWeight(237)
      .height(116)
      .padding({ left: 4, right: 4, top: 8, bottom: 8 })
      .borderRadius(12)
      .backgroundColor($r('sys.color.comp_background_tertiary'))
      .alignItems(HorizontalAlign.Start)
      .onClick((): void => {
        this.openVoices();
      })

      Column({ space: 8 }) {
        Row({ space: 4 }) {
          Text('边听边读')
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(13)
            .fontColor([$r('sys.color.font_secondary')])
        }
        .padding({ left: 8, right: 8 })

        Text(fqAudioSession.chapter !== null ? fqAudioSession.chapter.title : '')
          .fontSize(13)
          .lineHeight(17.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .padding({ left: 8, right: 8 })
          .layoutWeight(1)
      }
      .layoutWeight(133)
      .height(116)
      .padding({ left: 4, right: 4, top: 8, bottom: 8 })
      .borderRadius(12)
      .backgroundColor($r('sys.color.comp_background_tertiary'))
      .alignItems(HorizontalAlign.Start)
      .onClick((): void => {
        this.openReadAlong();
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: 12, right: 12, top: 16 })

  }

  /** 相关作品卡。 */
  @Builder
  private RelatedCard(work: FqRelatedWork) {
    Row({ space: 9 }) {
      if (work.cover.length > 0) {
        Image(work.cover)
          .width(44)
          .height(58)
          .borderRadius(6)
          .objectFit(ImageFit.Cover)
          .autoResize(true)
          .backgroundColor($r('sys.color.comp_background_secondary'))
          .draggable(false)
      } else {
        Column() {
          SymbolGlyph(work.kind === 'video' ? $r('sys.symbol.video') : $r('sys.symbol.book'))
            .fontSize(18)
            .fontColor([$r('sys.color.font_secondary')])
        }
        .width(44)
        .height(58)
        .borderRadius(6)
        .backgroundColor($r('sys.color.comp_background_secondary'))
        .justifyContent(FlexAlign.Center)
      }
      Column({ space: 5 }) {
        Text(work.title)
          .fontSize(12.5)
          .fontWeight(FontWeight.Medium)
          .lineHeight(16.9)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(work.label)
          .fontSize(11)
          .fontColor($r('sys.color.font_secondary'))
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width(218)
    .padding(8)
    .borderRadius(12)
    .backgroundColor($r('sys.color.comp_background_primary'))
    .border({ width: 0.8, color: $r('sys.color.comp_divider') })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.openRelated(work);
    })
  }

  /** 相关作品横排。 */
  @Builder
  private RelatedRow() {
    if (fqAudioSession.relatedWorks.length > 0) {
      Scroll() {
        Row({ space: 10 }) {
          ForEach(fqAudioSession.relatedWorks, (work: FqRelatedWork) => {
            this.RelatedCard(work)
          }, (work: FqRelatedWork) => `${work.kind}_${work.id}`)
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
      .padding({ left: 12, right: 12, top: 18 })
    }
  }

  // ---------------------------------------------------------------------------
  // 半模态
  // ---------------------------------------------------------------------------

  /** 声音设置：真人讲书行 + 智能朗读双列卡。 */
  @Builder
  private VoicesSheetBuilder() {
    CommonSheet({
      sheetTitle: '声音设置',
      showClose: true,
      showManage: true,
      manageIcon: $r('sys.symbol.waveform_1'),
      manageClick: (): void => {
        this.closeSheet();
        NavPathUtils.replace(ROUTE_TTS_ENGINES);
      },
      closeClick: (): void => {
        this.closeSheet();
      },
    }) {
      List({ space: 16 }) {
        if (!this.ttsOnly) {
          ListItem() {
            Column({ space: 10 }) {
              Row({ space: 12 }) {
                Column({ space: 3 }) {
                  Text('文字朗读')
                    .fontSize(15)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('sys.color.font_primary'))
                  Text('朗读引擎离线/在线合成正文，可与真人听书互切')
                    .fontSize(12)
                    .fontColor($r('sys.color.font_secondary'))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: fqAudioSession.ttsMode })
                  .onChange((isOn: boolean): void => {
                    if (isOn) {
                      fqAudioSession.switchToTts();
                    } else {
                      fqAudioSession.switchToOnline();
                    }
                  })
              }
              .width('100%')
              .padding({ left: 12, right: 12, top: 12, bottom: 12 })
              .borderRadius(8)
              .backgroundColor($r('sys.color.comp_background_list_card'))
            }
            .width('100%')
          }
        }
        if (fqAudioSession.ttsMode) {
          ListItem() {
            this.SheetSectionHeader('离线朗读', '设置', (): void => {
              this.openSheetRoute(ROUTE_TTS_SETTINGS);
            })
          }
          ListItem() {
            this.TtsEngineRow('系统朗读', '聆小珊 / 凌飞哲 · 离线可用', FQ_TTS_SYSTEM_ENGINE_ID)
          }
          ListItem() {
            this.SheetSectionHeader('分角色朗读', '管理', (): void => {
              this.openSheetRoute(ROUTE_VOICE_CASTS);
            })
          }
          ListItem() {
            this.BookRoleRow()
          }
          ListItem() {
            Column({ space: 10 }) {
              ForEach(this.voiceCasts(), (cast: FqVoiceCast) => {
                this.CastSelectRow(cast)
              }, (cast: FqVoiceCast) =>
                `cast_${cast.id}_${cast.name}_${cast.narratorEngineId}_${cast.roles.length}`
                + `_${this.castSelected(cast) ? 1 : 0}`)
            }
            .width('100%')
          }
          ListItem() {
            this.SheetSectionHeader('在线引擎', '管理', (): void => {
              this.openSheetRoute(ROUTE_TTS_ENGINES);
            })
          }
          ListItem() {
            Column({ space: 10 }) {
              ForEach(this.enabledTtsEngines(), (engine: FqHttpTtsEngine) => {
                this.TtsEngineRow(engine.name, '在线合成 · 需联网', engine.id)
              }, (engine: FqHttpTtsEngine) => `${engine.id}_${engine.enabled}`)
              if (this.enabledTtsEngines().length === 0) {
                Text('暂无在线引擎，可点右上角管理按钮导入 httpTTS 配置')
                  .fontSize(11.5)
                  .fontColor($r('sys.color.font_secondary'))
                  .alignSelf(ItemAlign.Start)
              }
            }
            .width('100%')
          }
        }
        if (fqAudioSession.ttsMode && this.activeTtsEngineId() === FQ_TTS_SYSTEM_ENGINE_ID) {
          ListItem() {
            Column({ space: 10 }) {
              Text('朗读音色')
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('sys.color.font_tertiary'))
                .alignSelf(ItemAlign.Start)

              ForEach(fqAudioSession.ttsVoices, (voice: FqTtsVoice) => {
                Row({ space: 8 }) {
                  Column({ space: 2 }) {
                    Text(voice.name)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .fontColor(this.ttsVoiceSelected(voice) ? appState.accentColor
                        : $r('sys.color.font_primary'))
                    if (voice.description.length > 0 || !voice.installed) {
                      Text(this.ttsVoiceSubtitle(voice))
                        .fontSize(11.5)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .fontColor($r('sys.color.font_secondary'))
                    }
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  if (fqAudioSession.ttsVoiceDownloading === voice.person) {
                    Progress({
                      value: fqAudioSession.ttsVoiceDownloadPercent >= 0
                        ? fqAudioSession.ttsVoiceDownloadPercent : 0,
                      total: 100,
                      type: ProgressType.Linear,
                    })
                      .width(44)
                      .height(4)
                      .borderRadius(2)
                      .color(appState.accentColor)
                      .style({ strokeWidth: 4 })
                  } else if (this.ttsVoiceSelected(voice)) {
                    SymbolGlyph($r('sys.symbol.checkmark'))
                      .fontSize(14)
                      .fontColor([appState.accentColor])
                  } else if (!voice.installed) {
                    Text('下载')
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(appState.accentColor)
                      .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                      .borderRadius(13)
                      .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.12))
                  }
                }
                .width('100%')
                .padding({ left: 12, right: 12, top: 10, bottom: 10 })
                .borderRadius(8)
                .backgroundColor(this.ttsVoiceSelected(voice)
                  ? FqColorUtils.withOpacity(appState.accentColor, 0.1)
                  : $r('sys.color.comp_background_list_card'))
                .border({
                  width: this.ttsVoiceSelected(voice) ? 1 : 0,
                  color: this.ttsVoiceSelected(voice)
                    ? FqColorUtils.withOpacity(appState.accentColor, 0.32) : Color.Transparent,
                })
                .onClick((): void => {
                  this.onTtsVoiceTap(voice);
                })
              }, (voice: FqTtsVoice) => `tts_${voice.person}_${voice.installed}`)
            }
          }
          .width('100%')
        }
        if (!fqAudioSession.ttsMode && fqAudioSession.toneSet.narratorTones.length > 0) {
          ListItem(){
             Column({ space: 10 }){
               this.SheetSectionHeader('真人讲书')

               ForEach(fqAudioSession.toneSet.narratorTones, (voice: FqAudioTone) => {
                Text(voice.title)
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .fontColor(this.voiceSelected(voice) ? appState.accentColor : $r('sys.color.font_primary'))
                  .width('100%')
                  .height(48)
                  .padding({ left: 12, right: 12 })
                  .borderRadius(8)
                  .backgroundColor(this.voiceSelected(voice) ? FqColorUtils.withOpacity(appState.accentColor, 0.1)
                    : $r('sys.color.comp_background_list_card'))
                  .border({
                    width: this.voiceSelected(voice) ? 1 : 0,
                    color: this.voiceSelected(voice) ? FqColorUtils.withOpacity(appState.accentColor, 0.32) : Color.Transparent,
                  })
                  .onClick((): void => {
                    fqAudioSession.selectNarrator(voice);
                    this.closeSheet();
                    this.scrollToneChipsToSelected();
                  })
              }, (voice: FqAudioTone) => voice.id)
            }.width('100%')
          }
        }
        if (!fqAudioSession.ttsMode && fqAudioSession.onlineToneOptions().length > 0) {
          ListItem() {
             Column({ space: 10 }){
               this.SheetSectionHeader('智能朗读')

               GridRow({ columns: 2, gutter: { x: 12, y: 12 } }) {
                ForEach(fqAudioSession.onlineToneOptions(), (voice: FqAudioTone) => {
                  GridCol() {
                    this.VoiceCard(voice)
                  }
                }, (voice: FqAudioTone) => voice.id)
              }.width('100%')
            }
          }.width('100%')
        }
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .padding({ left: 16, right: 16 })
      .contentEndOffset(appState.bottomRect)
    }
  }

  /** 声音设置小节标题（主题色竖条 + 加粗标题；可带右侧直达入口）。
   *  entryLabel 为空则不显示入口按钮。 */
  @Builder
  private SheetSectionHeader(title: string, entryLabel: string = '', onEntry?: () => void) {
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
        .layoutWeight(1)
      if (entryLabel.length > 0 && onEntry !== undefined) {
        Row({ space: 2 }) {
          Text(entryLabel)
            .fontSize(12)
            .fontColor(appState.accentColor)
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(12)
            .fontColor([appState.accentColor])
        }
        .padding({ left: 6, right: 2, top: 2, bottom: 2 })
        .onClick((): void => {
          if (onEntry !== undefined) {
            onEntry();
          }
        })
      }
    }
    .width('100%')
  }

  /** 声音面板朗读引擎行（系统/在线引擎通用；分角色朗读启用时不显示
   *  选中态，点选自动切回单引擎模式）。 */
  @Builder
  private TtsEngineRow(rowTitle: string, rowSubtitle: string, rowEngineId: string) {
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text(rowTitle)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor(this.ttsEngineRowSelected(rowEngineId) ? appState.accentColor
            : $r('sys.color.font_primary'))
        Text(rowSubtitle)
          .fontSize(11.5)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.ttsEngineRowSelected(rowEngineId)) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(14)
          .fontColor([appState.accentColor])
      }
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(8)
    .backgroundColor(this.ttsEngineRowSelected(rowEngineId)
      ? FqColorUtils.withOpacity(appState.accentColor, 0.1)
      : $r('sys.color.comp_background_list_card'))
    .border({
      width: this.ttsEngineRowSelected(rowEngineId) ? 1 : 0,
      color: this.ttsEngineRowSelected(rowEngineId)
        ? FqColorUtils.withOpacity(appState.accentColor, 0.32) : Color.Transparent,
    })
    .onClick((): void => {
      if (!this.ttsEngineRowSelected(rowEngineId)) {
        // 三种朗读模式互斥：点选引擎行自动关闭分角色朗读
        if (FqAppSettingsStore.getTtsCastId().length > 0) {
          this.pickCast('');
        }
        fqAudioSession.selectTtsEngine(rowEngineId);
      }
    })
  }

  /** 声音面板分角色朗读方案行（点选启用该方案，再点无动作）。 */
  @Builder
  private CastSelectRow(cast: FqVoiceCast) {
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text(cast.name)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor(this.castSelected(cast) ? appState.accentColor
            : $r('sys.color.font_primary'))
        Text(`旁白：${this.castNarratorText(cast)} · ${cast.roles.length} 个角色`)
          .fontSize(11.5)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.castSelected(cast)) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(14)
          .fontColor([appState.accentColor])
      }
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(8)
    .backgroundColor(this.castSelected(cast)
      ? FqColorUtils.withOpacity(appState.accentColor, 0.1)
      : $r('sys.color.comp_background_list_card'))
    .border({
      width: this.castSelected(cast) ? 1 : 0,
      color: this.castSelected(cast)
        ? FqColorUtils.withOpacity(appState.accentColor, 0.32) : Color.Transparent,
    })
    .onClick((): void => {
      if (!this.castSelected(cast)) {
        this.pickCast(cast.id);
      }
    })
  }

  /** 引擎行选中态（分角色朗读启用时引擎行不显示选中，突出当前朗读模式）。 */
  private ttsEngineRowSelected(rowEngineId: string): boolean {
    if (this.storeBus.voiceCastVersion < 0) {
      return false;
    }
    if (FqAppSettingsStore.getTtsCastId().length > 0) {
      return false;
    }
    return this.activeTtsEngineId() === rowEngineId;
  }

  /** 分角色朗读方案列表（读版本号建立刷新依赖）。 */
  private voiceCasts(): FqVoiceCast[] {
    if (this.storeBus.voiceCastVersion < 0) {
      return [];
    }
    return FqVoiceCastStore.all();
  }

  /** 方案是否为当前启用的分角色朗读方案。 */
  private castSelected(cast: FqVoiceCast): boolean {
    if (this.storeBus.voiceCastVersion < 0) {
      return false;
    }
    return FqAppSettingsStore.getTtsCastId() === cast.id;
  }

  /** 方案旁白引擎显示名。 */
  private castNarratorText(cast: FqVoiceCast): string {
    if (cast.narratorEngineId.length === 0) {
      return '跟随全局';
    }
    const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(cast.narratorEngineId);
    if (engine === null) {
      return '引擎已删除';
    }
    return engine.enabled ? engine.name : `${engine.name}（停用）`;
  }

  /** 当前书角色画像（读 bookRoleVersion 建立刷新依赖）。 */
  private bookRoleProfile(): FqBookRoleProfile | null {
    if (this.storeBus.bookRoleVersion < 0) {
      return null;
    }
    return FqVoiceBookRoleStore.byBookId(fqAudioSession.bookId);
  }

  /** 画像模型来源展示名。 */
  private roleModelText(model: string): string {
    if (model === 'llm-cloud') {
      return '在线识别';
    }
    if (model === 'llm-local') {
      return '端侧识别';
    }
    return '规则识别';
  }

  /** 入口行副标题：无画像引导识别，有画像展示角色数与来源（并入方案后标注）。 */
  private bookRoleSubtitle(): string {
    const profile: FqBookRoleProfile | null = this.bookRoleProfile();
    if (profile === null) {
      return '从书中抽样识别角色，约 1 分钟';
    }
    const applied: string = profile.appliedCastId.length > 0 ? ' · 已加入方案' : '';
    return `已识别 ${profile.roles.length} 个角色 · ${this.roleModelText(profile.model)}${applied}`;
  }

  /** 识别阶段文案。 */
  private rolePhaseText(phase: string): string {
    if (phase === 'sample') {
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

  /** 目录标题（供识别跳过序/公告等非正文章）。 */
  private chapterTitles(): string[] {
    const titles: string[] = [];
    for (const chapter of fqAudioSession.chapters) {
      titles.push(chapter.title);
    }
    return titles;
  }

  /** 本书来源（仅记录到画像，便于排障）。 */
  private bookSourceKind(): string {
    const bookId: string = fqAudioSession.bookId;
    if (FqLocalBookStore.isLocalBookId(bookId)) {
      return 'local';
    }
    if (fqIsShuqiBookId(bookId)) {
      return 'shuqi';
    }
    if (fqIsQimaoBookId(bookId)) {
      return 'qimao';
    }
    if (fqIsLegadoShelfId(bookId)) {
      return 'legado';
    }
    return '';
  }

  /** 声音面板「本书角色」入口行：无画像点击即识别，有画像进入角色页查看/编辑。 */
  @Builder
  private BookRoleRow() {
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text('本书角色')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
          .fontColor($r('sys.color.font_primary'))
        Text(this.roleScanning
          ? (this.roleProgress.length > 0 ? this.roleProgress : '准备中…')
          : this.bookRoleSubtitle())
          .fontSize(11.5)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.roleScanning) {
        CommonLoading({ sizeValue: 16 })
      } else {
        SymbolGlyph($r(this.bookRoleProfile() !== null
          ? 'sys.symbol.chevron_right' : 'sys.symbol.wand_and_stars'))
          .fontSize(14)
          .fontColor([appState.accentColor])
      }
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(8)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .onClick((): void => {
      if (this.roleScanning) {
        return;
      }
      const profile: FqBookRoleProfile | null = this.bookRoleProfile();
      if (profile !== null) {
        this.openBookRolesPage();
        return;
      }
      this.startRoleScan();
    })
  }

  /** 进入本书角色页（播控球开=覆盖进入，否则 push 返回听书页）。 */
  private openBookRolesPage(): void {
    BookRoleNavParams.bookId = fqAudioSession.bookId;
    BookRoleNavParams.bookTitle = fqAudioSession.title;
    this.openSubPage(ROUTE_BOOK_ROLES);
  }

  /** 选择/关闭分角色方案：同时维护本书绑定（每书一套；关闭即解绑）。 */
  private pickCast(castId: string): void {
    const bookId: string = fqAudioSession.bookId;
    if (castId.length === 0) {
      FqVoiceCastStore.unbindBook(bookId);
    } else {
      FqVoiceCastStore.bindBook(bookId, castId, fqAudioSession.title);
    }
    fqAudioSession.selectTtsCast(castId);
  }

  /** 声音面板小节标题右侧直达入口。 */
  private openSheetRoute(route: string): void {
    this.openSubPage(route);
  }

  /**
   * 听书页进入其它页面：开启播控球（听书播控样式 ball）时一律覆盖进入——
   * 球在任何页面都可回播放，再层层 push 会套娃，返回链混乱；
   * 未开球时才 push（返回即回听书页）。
   */
  private openSubPage(route: string): void {
    this.closeSheet();
    if (FqAppSettingsStore.getListenControlStyle() === 'ball') {
      NavPathUtils.replace(route);
      return;
    }
    NavPathUtils.push(route);
  }

  /** 触发本书角色识别（播放中先确认：端侧会话内存开销大，播放中识别易被系统回收）。 */
  private startRoleScan(): void {
    if (this.roleScanning || FqBookRoleScanner.isScanning()) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '角色识别进行中，请稍候', duration: 1500 });
      return;
    }
    if (fqAudioSession.bookId.length === 0 || fqAudioSession.chapters.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '本书暂无章节，无法识别角色', duration: 1500 });
      return;
    }
    if (FqVoiceCastStore.getAiConfig().mode === 'off') {
      this.getUIContext().getPromptAction().showToast({
        message: '识别方式已关闭，请先在分角色朗读页把「识别方式」改为自动/端侧/在线',
        duration: 2000,
      });
      return;
    }
    if (fqAudioSession.isSpeakingNow()) {
      // 端侧 4B 常驻内存大，与播放链路的识别会话并存会被系统内存回收杀进程
      this.getUIContext().getPromptAction().showToast({
        message: '请先暂停朗读，再识别本书角色',
        duration: 2000,
      });
      return;
    }
    this.runRoleScan();
  }

  private runRoleScan(silent: boolean = false): void {
    const context: common.Context = this.getUIContext().getHostContext() as common.Context;
    this.roleScanning = true;
    this.roleProgress = '抽样章节';
    FqBookRoleScanner.scan(context, fqAudioSession.bookId, fqAudioSession.title,
      fqAudioSession.chapters.length,
      (index: number): Promise<string> => fqAudioSession.chapterTextAt(index),
      {
        onProgress: (phase: string, current: number, total: number): void => {
          this.roleProgress = `${this.rolePhaseText(phase)} ${current}/${total}`;
        },
      }, this.bookSourceKind(), this.chapterTitles(), fqAudioSession.bookIntro)
      .then((profile: FqBookRoleProfile): void => {
        this.roleScanning = false;
        this.roleProgress = '';
        this.afterRoleScan(profile, silent);
      })
      .catch((error: Error): void => {
        this.roleScanning = false;
        this.roleProgress = '';
        if (silent || error.message === '已取消识别') {
          return;
        }
        const message: string = error.message.length > 0 ? error.message : '角色识别失败';
        this.getUIContext().getPromptAction()
          .showToast({ message: message, duration: 2000 });
      });
  }

  /** 识别完成：无角色直接提示；有角色确认并入当前方案（无方案则新建「书名 分角色」）。
   *  silent（开面板自动跑）不弹确认，只提示已识别，避免打断用户操作。 */
  private afterRoleScan(profile: FqBookRoleProfile, silent: boolean = false): void {
    if (profile.roles.length === 0) {
      if (!silent) {
        this.getUIContext().getPromptAction()
          .showToast({ message: '未识别到有对白的角色', duration: 1800 });
      }
      return;
    }
    if (silent) {
      this.getUIContext().getPromptAction().showToast({
        message: `已识别到 ${profile.roles.length} 个角色，点「本书角色」查看/编辑`,
        duration: 1800,
      });
      return;
    }
    const title: string = fqAudioSession.title.trim().length > 0
      ? fqAudioSession.title : profile.bookTitle;
    const pick: FqBookCastPick = fqPickBookCastTarget(profile, title);
    if (pick.cast === null) {
      this.getUIContext().getPromptAction().showToast({
        message: '方案数量已达上限，请先删除不用的方案', duration: 1800 });
      return;
    }
    if (pick.sharedTitles.length > 0) {
      const shared: FqVoiceCast = pick.cast;
      DialogManager.ShowConfirm('方案已被其他书共用',
        `方案「${shared.name}」还被「${pick.sharedTitles.join('、')}」使用。为本书复制一份独立方案？`,
        '复制独立方案', (): void => {
          const forked: FqVoiceCast | null = fqForkCastForBook(shared, title);
          if (forked === null) {
            this.getUIContext().getPromptAction().showToast({
              message: '方案数量已达上限，请先删除不用的方案', duration: 1800 });
            return;
          }
          this.confirmRoleApply(profile, forked);
        },
        '继续共用', (): void => {
          this.confirmRoleApply(profile, shared);
        });
      return;
    }
    this.confirmRoleApply(profile, pick.cast);
  }

  /** 识别后的应用确认 + 写入方案（每书一套：应用即绑定本书）。 */
  private confirmRoleApply(profile: FqBookRoleProfile, cast: FqVoiceCast): void {
    DialogManager.ShowConfirm(`识别到 ${profile.roles.length} 个角色`,
      `是否并入方案「${cast.name}」？角色音色先跟随旁白，可在方案页逐个调整。`, '应用',
      (): void => {
        const outcome: FqBookRoleApplyOutcome = fqApplyBookRolesAndAssign(profile, cast);
        if (FqAppSettingsStore.getTtsCastId() !== cast.id) {
          this.pickCast(cast.id);
        }
        this.getUIContext().getPromptAction().showToast({
          message: outcome.summary,
          duration: 2600,
        });
      });
  }

  /** 打开声音面板时静默识别（仅离线朗读 + 端侧模型已就绪 + 本书无画像 + 未在播放，
   *  避免播放中抢端侧内存、也避免静默消耗在线识别额度）。 */
  private maybeSilentRoleScan(): void {
    if (!fqAudioSession.ttsMode || this.roleScanning || FqBookRoleScanner.isScanning()) {
      return;
    }
    if (this.bookRoleProfile() !== null || fqAudioSession.chapters.length === 0
      || fqAudioSession.isSpeakingNow()) {
      return;
    }
    const mode: string = FqVoiceCastStore.getAiConfig().mode;
    if (mode !== 'llm' && mode !== 'auto') {
      return;
    }
    const context: common.Context = this.getUIContext().getHostContext() as common.Context;
    FqLlmModel.isInstalled(context, FQ_LLM_MODEL_QWEN3_4B)
      .then((installed: boolean): void => {
        if (!installed || this.roleScanning || this.bookRoleProfile() !== null) {
          return;
        }
        this.runRoleScan(true);
      })
      .catch((_error: Error): void => {
        // 模型状态查询失败按未下载处理
      });
  }

  /** 智能朗读音色卡（双列网格单元）。 */
  @Builder
  private VoiceCard(voice: FqAudioTone) {
    Column({ space: 4 }) {
      Row({ space: 4 }) {
        Text(voice.title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor(this.voiceSelected(voice) ? appState.accentColor : $r('sys.color.font_primary'))
          .layoutWeight(1)
        if (this.voiceSelected(voice)) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(14)
            .fontColor([appState.accentColor])
        }
      }
      .width('100%')
      if (voice.description.length > 0) {
        Text(voice.description)
          .fontSize(12)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor($r('sys.color.font_secondary'))
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .height(64)
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(8)
    .backgroundColor(this.voiceSelected(voice) ? FqColorUtils.withOpacity(appState.accentColor, 0.1)
      : $r('sys.color.comp_background_list_card'))
    .border({
      width: this.voiceSelected(voice) ? 1 : 0,
      color: this.voiceSelected(voice) ? FqColorUtils.withOpacity(appState.accentColor, 0.32) : Color.Transparent,
    })
    .onClick((): void => {
      fqAudioSession.selectTone(voice);
      this.closeSheet();
      this.scrollToneChipsToSelected();
    })
  }

  /** 目录：公共 FqCatalogSheet，点击章节切播。 */
  @Builder
  private CatalogSheetBuilder() {
    FqCatalogSheet({
      chapters: fqAudioSession.chapters,
      fontColor: $r('sys.color.font_primary'),
      currentChapterIndex: fqAudioSession.index,
      progressOf: (index: number): string => this.catalogProgressOf(index),
      openToken: this.catalogOpenToken,
      contentEndExtra: appState.bottomRect,
      chapterClick: (index: number): void => {
        this.closeSheet();
        fqAudioSession.openChapter(index,
          new FqChapterOpenOptions(fqAudioSession.requestedToneId, 0, true, false));
      },
    })
  }

  /** 播放倍速。 */
  @Builder
  private RatesSheetBuilder() {
    CommonSheet({
      sheetTitle: '播放倍速',
      showClose: true,
      closeClick: (): void => {
        this.closeSheet();
      },
    }) {
      Column({ space: 0 }) {
        ForEach(FQ_RATES, (rate: number) => {
          Row() {
            Text(`${rate}x`)
              .fontSize(15)
              .fontColor(rate === fqAudioSession.rate ? appState.accentColor
                : $r('sys.color.font_primary'))
            Blank()
            if (rate === fqAudioSession.rate) {
              SymbolGlyph($r('sys.symbol.checkmark'))
                .fontSize(16)
                .fontColor([appState.accentColor])
            }
          }
          .width('100%')
          .height(48)
          .borderRadius(8)
          .padding({ left: 10, right: 10 })
          .backgroundColor(rate === fqAudioSession.rate ? FqColorUtils.withOpacity(appState.accentColor, 0.1) : Color.Transparent)
          .onClick((): void => {
            fqAudioSession.setRate(rate);
            this.closeSheet();
          })
        }, (rate: number) => `rate_${rate}`)
      }
      .width('100%')
      .padding({ left: 12, right: 12 })
    }
  }

  /** 定时关闭：生效方式菜单 / 分钟档 / 播完本章 / 自定义播放章节。 */
  @Builder
  private SleepSheetBuilder() {
    CommonSheet({
      sheetTitle: '定时关闭',
      showClose: true,
      closeClick: (): void => {
        this.closeSheet();
      },
    }) {
      Column({ space: 0 }) {
        Row() {
          Text('定时关闭生效方式')
            .fontSize(15)
            .fontColor($r('sys.color.font_primary'))
          Blank()
          Row({ space: 2 }) {
            Text(this.sleepModeLabel())
              .fontSize(12)
              .fontColor(fqAudioSession.sleepMode === FQ_SLEEP_MODE_OFF
                ? $r('sys.color.font_primary') : '#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            SymbolGlyph($r('sys.symbol.chevron_down'))
              .fontSize(12)
              .fontColor([fqAudioSession.sleepMode === FQ_SLEEP_MODE_OFF
                ? $r('sys.color.font_primary') : '#FFFFFF'])
          }
          .backgroundColor(fqAudioSession.sleepMode === FQ_SLEEP_MODE_OFF
            ? $r('app.color.reader_chip_bg') : appState.accentColor)
          .borderRadius(13)
          .padding({ left: 12, right: 10, top: 6, bottom: 6 })
          .constraintSize({ maxWidth: 150 })
          .id(FQ_LISTEN_SLEEP_MODE_ANCHOR)
          .onClick((): void => {
            this.openSleepModeMenu();
          })
        }
        .width('100%')
        .height(48)
        .padding({ left: 10, right: 10 })
        Divider()
          .color($r('sys.color.comp_divider'))
          .margin({ top: 2, bottom: 6, left: 10, right: 10 })
        ForEach(FQ_SLEEP_MINUTES, (minutes: number) => {
          Row() {
            Text(`${minutes} 分钟后`)
              .fontSize(15)
              .fontColor(fqAudioSession.sleepMinutesChoice === minutes ? appState.accentColor
                : $r('sys.color.font_primary'))
            Blank()
            if (fqAudioSession.sleepMinutesChoice === minutes) {
              SymbolGlyph($r('sys.symbol.checkmark'))
                .fontSize(16)
                .fontColor([appState.accentColor])
            }
          }
          .width('100%')
          .height(48)
          .padding({ left: 10, right: 10 })
          .borderRadius(8)
          .backgroundColor(fqAudioSession.sleepMinutesChoice === minutes
            ? FqColorUtils.withOpacity(appState.accentColor, 0.1) : Color.Transparent)
          .onClick((): void => {
            fqAudioSession.setSleepMinutes(minutes);
            this.closeSheet();
            promptAction.showToast({ message: `将在 ${minutes} 分钟后停止播放`, duration: 1500 });
          })
        }, (minutes: number) => `sleep_${minutes}`)
        Row() {
          Text('自定义播放时间')
            .fontSize(15)
            .fontColor(this.isCustomSleepMinutesActive() ? appState.accentColor
              : $r('sys.color.font_primary'))
          Blank()
          if (this.isCustomSleepMinutesActive()) {
            Text(`剩余 ${Math.ceil(fqAudioSession.sleepRemainingSec / 60)} 分钟`)
              .fontSize(13)
              .fontColor(appState.accentColor)
              .margin({ right: 4 })
          }
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(16)
            .fontColor([$r('sys.color.font_secondary')])
        }
        .width('100%')
        .height(48)
        .padding({ left: 10, right: 10 })
        .borderRadius(8)
        .backgroundColor(this.isCustomSleepMinutesActive()
          ? FqColorUtils.withOpacity(appState.accentColor, 0.1) : Color.Transparent)
        .onClick((): void => {
          this.openSleepMinutesDialog();
        })
        Row() {
          Text('播完本章')
            .fontSize(15)
            .fontColor(fqAudioSession.sleepAtChapterEnd ? appState.accentColor
              : $r('sys.color.font_primary'))
          Blank()
          if (fqAudioSession.sleepAtChapterEnd) {
            SymbolGlyph($r('sys.symbol.checkmark'))
              .fontSize(16)
              .fontColor([appState.accentColor])
          }
        }
        .width('100%')
        .height(48)
        .padding({ left: 10, right: 10 })
        .borderRadius(8)
        .backgroundColor(fqAudioSession.sleepAtChapterEnd ? FqColorUtils.withOpacity(appState.accentColor, 0.1) : Color.Transparent)
        .onClick((): void => {
          fqAudioSession.setSleepAtChapterEnd();
          this.closeSheet();
          promptAction.showToast({ message: '将在播完本章后停止', duration: 1500 });
        })
        Row() {
          Text('自定义播放章节')
            .fontSize(15)
            .fontColor(fqAudioSession.sleepChapterRemaining > 0 ? appState.accentColor
              : $r('sys.color.font_primary'))
          Blank()
          if (fqAudioSession.sleepChapterRemaining > 0) {
            Text(`剩余 ${fqAudioSession.sleepChapterRemaining} 章`)
              .fontSize(13)
              .fontColor(appState.accentColor)
              .margin({ right: 4 })
          }
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(16)
            .fontColor([$r('sys.color.font_secondary')])
        }
        .width('100%')
        .height(48)
        .padding({ left: 10, right: 10 })
        .borderRadius(8)
        .backgroundColor(fqAudioSession.sleepChapterRemaining > 0
          ? FqColorUtils.withOpacity(appState.accentColor, 0.1) : Color.Transparent)
        .onClick((): void => {
          this.openSleepChaptersDialog();
        })
      }
      .width('100%')
      .padding({ left: 12, right: 12 })
    }
  }

  /** 定时关闭生效方式文案。 */
  private sleepModeLabel(): string {
    if (fqAudioSession.sleepMode === FQ_SLEEP_MODE_GLOBAL) {
      return '全局生效';
    }
    if (fqAudioSession.sleepMode === FQ_SLEEP_MODE_SESSION) {
      return '此次生效';
    }
    return '关闭';
  }

  /** 定时关闭生效方式菜单（关闭 / 此次生效 / 全局生效）。 */
  private openSleepModeMenu(): void {
    const items: Array<FqMenuItem> = [];
    const offItem: FqMenuItem = new FqMenuItem();
    offItem.label = '关闭';
    offItem.selected = fqAudioSession.sleepMode === FQ_SLEEP_MODE_OFF;
    offItem.endIcon = fqAudioSession.sleepMode === FQ_SLEEP_MODE_OFF ? $r('sys.symbol.checkmark') : '';
    offItem.onAction = (): void => {
      FqMenu.dismiss();
      fqAudioSession.setSleepMode(FQ_SLEEP_MODE_OFF);
      promptAction.showToast({ message: '已关闭定时', duration: 1500 });
    };
    items.push(offItem);
    const sessionItem: FqMenuItem = new FqMenuItem();
    sessionItem.label = '此次生效';
    sessionItem.selected = fqAudioSession.sleepMode === FQ_SLEEP_MODE_SESSION;
    sessionItem.endIcon = fqAudioSession.sleepMode === FQ_SLEEP_MODE_SESSION
      ? $r('sys.symbol.checkmark') : '';
    sessionItem.onAction = (): void => {
      FqMenu.dismiss();
      fqAudioSession.setSleepMode(FQ_SLEEP_MODE_SESSION);
      promptAction.showToast({ message: '定时仅此次生效', duration: 1500 });
    };
    items.push(sessionItem);
    const globalItem: FqMenuItem = new FqMenuItem();
    globalItem.label = '全局生效';
    globalItem.selected = fqAudioSession.sleepMode === FQ_SLEEP_MODE_GLOBAL;
    globalItem.endIcon = fqAudioSession.sleepMode === FQ_SLEEP_MODE_GLOBAL
      ? $r('sys.symbol.checkmark') : '';
    globalItem.onAction = (): void => {
      FqMenu.dismiss();
      fqAudioSession.setSleepMode(FQ_SLEEP_MODE_GLOBAL);
      promptAction.showToast({ message: '定时已设为全局生效', duration: 1500 });
    };
    items.push(globalItem);
    FqMenu.open(this.getUIContext(), FQ_LISTEN_SLEEP_MODE_ANCHOR, items);
  }

  /** 当前是否命中自定义播放时间（非 15/30/60 预设分钟档）。 */
  private isCustomSleepMinutesActive(): boolean {
    return fqAudioSession.sleepRemainingSec > 0 && fqAudioSession.sleepMinutesChoice > 0
      && FQ_SLEEP_MINUTES.indexOf(fqAudioSession.sleepMinutesChoice) < 0;
  }

  /** 自定义播放时间弹窗：输入分钟数，到点关闭。 */
  private openSleepMinutesDialog(): void {
    const initial: string = fqAudioSession.sleepMinutesChoice > 0
      ? `${fqAudioSession.sleepMinutesChoice}` : '30';
    this.closeSheet();
    DialogManager.InputNumberField('自定义播放时间', initial, '输入分钟数',
      '播放指定分钟后自动停止', 1, 1440, (value: number): void => {
        fqAudioSession.setSleepMinutes(value);
        promptAction.showToast({ message: `将在 ${value} 分钟后停止播放`, duration: 1500 });
      });
  }

  /** 自定义播放章节弹窗：输入章节数，播放完 N 章后关闭。 */
  private openSleepChaptersDialog(): void {
    const initial: string = fqAudioSession.sleepChapterRemaining > 0
      ? `${fqAudioSession.sleepChapterRemaining}` : '1';
    this.closeSheet();
    DialogManager.InputNumberField('自定义播放章节', initial, '输入章节数',
      '播放完指定章节数后自动停止', 1, 999, (value: number): void => {
        fqAudioSession.setSleepChapters(value);
        promptAction.showToast({ message: `将在播完 ${value} 章后停止`, duration: 1500 });
      });
  }

  /** 更多（播放设置）：定时 / 目录 / 自动连播。 */
  @Builder
  private MoreSheetBuilder() {
    CommonSheet({
      sheetTitle: '播放设置',
      showClose: true,
      closeClick: (): void => {
        this.closeSheet();
      },
    }) {
      Column() {
        Column() {
        Row({ space: 12 }) {
          Column() {
            SymbolGlyph($r('sys.symbol.timer'))
              .fontSize(20)
              .fontColor(['#FF3B82F6'])
          }
          .width(38)
          .height(38)
          .borderRadius(10)
          .backgroundColor('#1A3B82F6')
          .justifyContent(FlexAlign.Center)
          Column({ space: 2 }) {
            Text('定时关闭')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.font_primary'))
            Text(this.sleepSummary())
              .fontSize(12.5)
              .fontColor(fqAudioSession.sleepActive ? '#FF3B82F6'
                : $r('sys.color.font_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(18)
            .fontColor([$r('sys.color.font_secondary')])
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 12 })
        .onClick((): void => {
          this.openSheet(FqListenSheetKind.sleep);
        })

        Divider()
          .color($r('sys.color.comp_divider'))
          .margin({ left: 68, right: 16 })

        Row({ space: 12 }) {
          Column() {
            SymbolGlyph($r('sys.symbol.list_bullet'))
              .fontSize(20)
              .fontColor(['#FF10B981'])
          }
          .width(38)
          .height(38)
          .borderRadius(10)
          .backgroundColor('#1A10B981')
          .justifyContent(FlexAlign.Center)
          Column({ space: 2 }) {
            Text('书籍目录')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.font_primary'))
            Text(`共 ${fqAudioSession.chapters.length} 章`)
              .fontSize(12.5)
              .fontColor($r('sys.color.font_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(18)
            .fontColor([$r('sys.color.font_secondary')])
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 12 })
        .onClick((): void => {
          this.openCatalog();
        })

        Divider()
          .color($r('sys.color.comp_divider'))
          .margin({ left: 68, right: 16 })

        Row({ space: 12 }) {
          Column() {
            SymbolGlyph($r('sys.symbol.forward_end_fill'))
              .fontSize(20)
              .fontColor(['#FFF59E0B'])
          }
          .width(38)
          .height(38)
          .borderRadius(10)
          .backgroundColor('#1AF59E0B')
          .justifyContent(FlexAlign.Center)
          Column({ space: 2 }) {
            Text('自动下一章')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.font_primary'))
            Text('当前章节播完后自动连播')
              .fontSize(12.5)
              .fontColor($r('sys.color.font_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: fqAudioSession.autoAdvance })
            .onChange((isOn: boolean): void => {
              fqAudioSession.setAutoAdvance(isOn);
            })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 12 })
      }
      .width('100%')
      .borderRadius(18)
      .backgroundColor($r('sys.color.comp_background_list_card'))
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 16, right: 16, top: 12, bottom: 20 })
    }
  }

  /** 章节试读全文。 */
  @Builder
  private ExcerptSheetBuilder() {
    CommonSheet({
      sheetTitle: '章节试读',
      showClose: true,
      closeClick: (): void => {
        this.closeSheet();
      },
    }) {
      Scroll() {
        Text(fqAudioSession.excerpt)
          .fontSize(15)
          .lineHeight(25.5)
          .fontColor($r('sys.color.font_primary'))
          .width('100%')
          .padding({ left: 20, right: 20, bottom: 24 })
      }
      .scrollBar(BarState.Off)
      .width('100%')
      .height('100%')
    }
  }

  /** 章评：公共 FqCommentSheet（当前章章末聚合桶）。 */
  @Builder
  private CommentsSheetBuilder() {
    FqCommentSheet({
      bookId: fqAudioSession.bookId,
      fontColor: $r('sys.color.font_primary'),
      commentLabel: '章评',
      chapterItemId: this.currentChapterItemId(),
      chapterVersion: this.currentChapterVersion(),
      openToken: this.commentsOpenToken,
      replyBookId: fqAudioSession.bookId,
    })
  }

  /** 当前播章 itemId（章评入口；无章节时空串回退书评）。 */
  private currentChapterItemId(): string {
    const chapter: FqChapter | null = fqAudioSession.chapter;
    return chapter !== null ? chapter.itemId : '';
  }

  /** 当前播章内容版本（章评接口必传）。 */
  private currentChapterVersion(): string {
    const chapter: FqChapter | null = fqAudioSession.chapter;
    return chapter !== null ? chapter.version : '';
  }

  /** 单 bindSheet：按 activeSheet 切换半模态内容。 */
  @Builder
  private ActiveSheetBuilder() {
    if (this.activeSheet === FqListenSheetKind.voices) {
      this.VoicesSheetBuilder()
    } else if (this.activeSheet === FqListenSheetKind.catalog) {
      this.CatalogSheetBuilder()
    } else if (this.activeSheet === FqListenSheetKind.rates) {
      this.RatesSheetBuilder()
    } else if (this.activeSheet === FqListenSheetKind.sleep) {
      this.SleepSheetBuilder()
    } else if (this.activeSheet === FqListenSheetKind.more) {
      this.MoreSheetBuilder()
    } else if (this.activeSheet === FqListenSheetKind.excerpt) {
      this.ExcerptSheetBuilder()
    } else if (this.activeSheet === FqListenSheetKind.comments) {
      this.CommentsSheetBuilder()
    }
  }

  /**
     * 离线缓存选章半模态（公共 FqCacheSheet 组件，独立宿主节点）：
     * 按当前书 + 当前音色查已缓存集合与任务态；标题栏「管理」进听书缓存页。
     */
  @Builder
  private CacheSheetBuilder() {
    FqCacheSheet({
      sheetTitle: `离线缓存 · ${fqAudioSession.title}`,
      items: fqAudioSession.chapters,
      currentIndex: fqAudioSession.index,
      downloadedIds: this.cacheDownloadedIds,
      taskViewOf: (itemId: string): FqCacheTaskView | null =>
        this.dl.taskOfItem(fqAudioSession.bookId, itemId, fqAudioSession.toneId),
      openToken: this.cacheOpenToken,
      itemLabel: '章',
      manageClick: (): void => {
        this.closeCacheSheet();
        NavPathUtils.replace(ROUTE_CACHED_AUDIO);
      },
      closeClick: (): void => {
        this.closeCacheSheet();
      },
      download: (itemIds: string[]): void => {
        this.confirmCacheDownload(itemIds);
      },
      taskClick: (itemId: string): void => {
        this.onCacheTaskClick(itemId);
      },
    })
  }

  // ---------------------------------------------------------------------------
  // 行为
  // ---------------------------------------------------------------------------

  private openCatalog(): void {
    this.catalogOpenToken += 1;
    this.openSheet(FqListenSheetKind.catalog);
  }

  private openVoices(): void {
    this.openSheet(FqListenSheetKind.voices);
    this.maybeSilentRoleScan();
  }

  /** 打开半模态：切换内容并置 isShow（使旧延迟关闭失效）。 */
  private openSheet(kind: FqListenSheetKind): void {
    this.sheetCloseToken += 1;
    this.activeSheet = kind;
    this.sheetVisible = true;
  }

  /**
   * 关闭半模态：仅切 isShow，内容（activeSheet）保留到下次 openSheet 再切换。
   * 标题栏（HDS menu）事件回调内同步改 isShow 会因重入渲染被丢弃，故延迟一拍；
   * 关闭时同步清空 builder 内容（activeSheet=none）同样会导致面板残留，故不清理。
   */
  private closeSheet(): void {
    const token: number = ++this.sheetCloseToken;
    setTimeout((): void => {
      if (token === this.sheetCloseToken) {
        this.sheetVisible = false;
      }
    }, 0);
  }

  /** 打开离线缓存选章半模态：刷新当前书 + 音色的已缓存集合后呼出。 */
  private openCacheSheet(): void {
    if (fqAudioSession.chapters.length === 0) {
      promptAction.showToast({ message: '章节目录加载中', duration: 1500 });
      return;
    }
    this.refreshCacheSheetState();
    this.cacheOpenToken += 1;
    this.getUIContext().animateTo({ duration: 200 }, (): void => {
      this.cacheSheetVisible = true;
    });
  }

  /** 刷新当前书 + 当前音色的已缓存章节集合。 */
  private refreshCacheSheetState(): void {
    this.cacheDownloadedIds =
      FqAudioCacheStore.cachedItemIds(fqAudioSession.bookId, fqAudioSession.toneId);
  }

  /** 关闭离线缓存半模态：延迟一拍置 isShow（面板事件内同步改 isShow 会被框架丢弃）。 */
  private closeCacheSheet(): void {
    const token: number = ++this.cacheCloseToken;
    setTimeout((): void => {
      if (token === this.cacheCloseToken) {
        this.getUIContext().animateTo({ duration: 200 }, (): void => {
          this.cacheSheetVisible = false;
        });
      }
    }, 0);
  }

  /** 下载勾选章（FqCacheSheet 回传 itemId 数组；已缓存/已在队列的 enqueue 内部跳过）。 */
  private confirmCacheDownload(itemIds: string[]): void {
    if (itemIds.length === 0) {
      return;
    }
    const chapters: FqChapter[] = fqAudioSession.chapters;
    for (let i: number = 0; i < chapters.length; i++) {
      const chapter: FqChapter | undefined = chapters[i];
      if (chapter !== undefined && itemIds.includes(chapter.itemId)) {
        this.dl.enqueue(fqAudioSession.bookId, chapter.itemId, fqAudioSession.toneId,
          chapter.title, fqAudioSession.title, fqAudioSession.cover, i + 1);
      }
    }
  }

  /** 缓存任务格点击（FqCacheSheet 转发）：失败重试 / 暂停继续。 */
  private onCacheTaskClick(itemId: string): void {
    const task: FqAudioDownloadTask | null =
      this.dl.taskOfItem(fqAudioSession.bookId, itemId, fqAudioSession.toneId);
    if (task === null) {
      return;
    }
    if (task.status === AudioDownloadStatus.Failed) {
      this.dl.retry(task.key);
    } else if (task.status === AudioDownloadStatus.Paused) {
      this.dl.resume(task.key);
    }
  }

  /** 各半模态高度（对齐原分挂 bindSheet 时 FqSheetOptions 的高度）。 */
  private sheetHeight(): SheetSize | Length {
    switch (this.activeSheet) {
      case FqListenSheetKind.voices:
        return fqRatioScreenHeightVp(0.72);
      case FqListenSheetKind.rates:
        return 380;
      case FqListenSheetKind.sleep:
        return 528;
      case FqListenSheetKind.more:
        return 400;
      case FqListenSheetKind.excerpt:
        return 460;
      case FqListenSheetKind.comments:
        return fqCommentSheetHeightVp();
      default:
        return 600;
    }
  }

  private toggleShelf(): void {
    FqShelfAdd.toggle(
      new FqShelfItem(fqAudioSession.bookId, 'audio', fqAudioSession.title, fqAudioSession.cover),
      (added: boolean): void => {
        this.shelfRefresh += 1;
        promptAction.showToast({ message: added ? '已加入书架' : '已移出书架', duration: 1500 });
      });
  }

  private openRelated(work: FqRelatedWork): void {
    if (work.id.length === 0) {
      return;
    }
    fqPushBookOrDetail(work.id, work.kind === 'video' ? 'video' : 'book', work.title, work.cover);
  }

  /** 边听边读：进阅读页跟读（播放不停，阅读页高亮朗读段落并自动翻页/跟章）。
   *  覆盖跳转（替换栈顶，与阅读页「听书」对称）：返回不再回到旧听书页，
   *  避免 听书↔阅读 来回切换无限叠栈。 */
  private openReadAlong(): void {
    if (fqAudioSession.bookId.length === 0) {
      return;
    }
    if (fqIsLegadoShelfId(fqAudioSession.bookId)) {
      if (fqAudioSession.externalMode) {
        // 书源听书：正文规则只返回音频直链，无章节文字可跟读
        promptAction.showToast({
          message: '书源听书仅提供音频，没有正文可跟读',
          duration: 1800,
        });
        return;
      }
      // 书源小说（离线朗读/TTS）：只读阅读页跟读，注入书源正文加载器
      const ctx: FqLegadoReaderContext | null = this.legadoTextCtx !== null
        ? this.legadoTextCtx : FqLegadoReaderContext.fromShelfId(fqAudioSession.bookId);
      if (ctx === null) {
        promptAction.showToast({ message: '书源上下文缺失，请重新进入本书', duration: 1800 });
        return;
      }
      ReaderNavParams.id = fqAudioSession.bookId;
      ReaderNavParams.kind = 'book';
      ReaderNavParams.title = fqAudioSession.title;
      ReaderNavParams.cover = fqAudioSession.cover;
      ReaderNavParams.chapterIndex = fqAudioSession.index;
      ReaderNavParams.listenAlong = true;
      ReaderNavParams.readOnly = true;
      ReaderNavParams.presetChapters = fqAudioSession.chapters;
      ReaderNavParams.chapterLoader = (chapter: FqChapter): Promise<string> => ctx.loadText(chapter);
      ReaderNavParams.legadoCtx = ctx;
      NavPathUtils.replace(ROUTE_READER2);
      return;
    }
    if (fqIsShuqiBookId(fqAudioSession.bookId)) {
      // 书旗：只读阅读页跟读（shuqi 前缀 id + 预载目录 + 注入正文加载器）
      const rawBookId: string = fqShuqiRawBookId(fqAudioSession.bookId);
      ReaderNavParams.id = fqAudioSession.bookId;
      ReaderNavParams.kind = 'book';
      ReaderNavParams.title = fqAudioSession.title;
      ReaderNavParams.cover = fqAudioSession.cover;
      ReaderNavParams.chapterIndex = fqAudioSession.index;
      ReaderNavParams.listenAlong = true;
      ReaderNavParams.readOnly = true;
      ReaderNavParams.presetChapters = fqAudioSession.chapters;
      ReaderNavParams.chapterLoader = (chapter: FqChapter): Promise<string> => {
        return FqBackend.get().shuqiChapterText(rawBookId, chapter.itemId, chapter.title);
      };
      NavPathUtils.replace(ROUTE_READER2);
      return;
    }
    if (fqIsQimaoBookId(fqAudioSession.bookId)) {
      // 七猫：只读阅读页跟读（qimao 前缀 id + 预载目录 + 注入正文加载器）
      const rawBookId: string = fqQimaoRawBookId(fqAudioSession.bookId);
      ReaderNavParams.id = fqAudioSession.bookId;
      ReaderNavParams.kind = 'book';
      ReaderNavParams.title = fqAudioSession.title;
      ReaderNavParams.cover = fqAudioSession.cover;
      ReaderNavParams.chapterIndex = fqAudioSession.index;
      ReaderNavParams.listenAlong = true;
      ReaderNavParams.readOnly = true;
      ReaderNavParams.presetChapters = fqAudioSession.chapters;
      ReaderNavParams.chapterLoader = (chapter: FqChapter): Promise<string> => {
        return FqBackend.get().qimaoChapterText(rawBookId, chapter.itemId, chapter.title);
      };
      NavPathUtils.replace(ROUTE_READER2);
      return;
    }
    ReaderNavParams.id = fqAudioSession.bookId;
    ReaderNavParams.kind = fqAudioSession.tab === '小说' ? 'book' : 'audio';
    ReaderNavParams.title = fqAudioSession.title;
    ReaderNavParams.cover = fqAudioSession.cover;
    ReaderNavParams.chapterIndex = fqAudioSession.index;
    ReaderNavParams.listenAlong = true;
    NavPathUtils.replace(ROUTE_READER2);
  }

  /** 音色条显示列表（保持原始顺序，滚动定位到选中项）。 */
  private toneChips(): FqAudioTone[] {
    if (fqAudioSession.ttsMode) {
      const castChip: FqAudioTone | null = this.activeCastChip();
      if (castChip !== null) {
        // 分角色朗读启用：分角色 chip 置顶选中，后接引擎 chip（点选切回单引擎）
        const chips: FqAudioTone[] = [castChip];
        for (const chip of this.ttsEngineChips()) {
          chips.push(chip);
        }
        return chips;
      }
      if (this.activeTtsEngineId() !== FQ_TTS_SYSTEM_ENGINE_ID) {
        return this.ttsEngineChips();
      }
      return this.ttsVoiceChips();
    }
    return fqAudioSession.hasFixedTone
      ? fqAudioSession.toneSet.narratorTones : fqAudioSession.toneSet.ttsTones;
  }

  /** 分角色朗读启用时音色条置顶 chip（未启用/方案已删返回 null）。
   *  读版本号建立方案选中切换的刷新依赖。 */
  private activeCastChip(): FqAudioTone | null {
    if (this.storeBus.voiceCastVersion < 0) {
      return null;
    }
    const castId: string = FqAppSettingsStore.getTtsCastId();
    if (castId.length === 0) {
      return null;
    }
    const cast: FqVoiceCast | null = FqVoiceCastStore.byId(castId);
    if (cast === null) {
      return null;
    }
    return new FqAudioTone(`${FQ_TTS_CAST_CHIP_PREFIX}${cast.id}`, cast.name,
      '分角色朗读', '', '', false);
  }

  /** 当前生效朗读引擎 id（未选/停用/不存在回退系统）。 */
  private activeTtsEngineId(): string {
    const id: string = fqAudioSession.ttsEngineId;
    if (id === FQ_TTS_SYSTEM_ENGINE_ID) {
      return FQ_TTS_SYSTEM_ENGINE_ID;
    }
    const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(id);
    if (engine === null || !engine.enabled) {
      return FQ_TTS_SYSTEM_ENGINE_ID;
    }
    return id;
  }

  /** 已启用的 http 朗读引擎列表。 */
  private enabledTtsEngines(): FqHttpTtsEngine[] {
    const engines: FqHttpTtsEngine[] = [];
    for (const engine of FqTtsEngineStore.all()) {
      if (engine.enabled) {
        engines.push(engine);
      }
    }
    return engines;
  }

  /** http 引擎音色条（系统朗读 + 已启用在线引擎）。 */
  private ttsEngineChips(): FqAudioTone[] {
    const chips: FqAudioTone[] = [];
    chips.push(new FqAudioTone(FQ_TTS_SYSTEM_ENGINE_ID, '系统朗读',
      '聆小珊 / 凌飞哲', '', '', false));
    for (const engine of this.enabledTtsEngines()) {
      chips.push(new FqAudioTone(engine.id, engine.name, '在线引擎', '', '', false));
    }
    return chips;
  }

  /** 离线朗读音色条（ttsVoices → FqAudioTone 映射，未安装/下载中副标题提示）。 */
  private ttsVoiceChips(): FqAudioTone[] {
    const chips: FqAudioTone[] = [];
    for (const voice of fqAudioSession.ttsVoices) {
      chips.push(new FqAudioTone(`${voice.person}`, voice.name, this.ttsVoiceSubtitle(voice),
        '', '', false));
    }
    return chips;
  }

  /** 离线朗读音色副标题（下载中 / 未安装 / 描述）。 */
  private ttsVoiceSubtitle(voice: FqTtsVoice): string {
    if (fqAudioSession.ttsVoiceDownloading === voice.person) {
      const percent: number = fqAudioSession.ttsVoiceDownloadPercent;
      return percent >= 0 ? `正在下载音色 ${percent}%` : '正在下载音色…';
    }
    if (!voice.installed) {
      return `${voice.description}（未安装，点击下载）`;
    }
    return voice.description;
  }

  /** 声音面板音色行点击：下载中忽略 / 未安装下载 / 已安装选中。 */
  private onTtsVoiceTap(voice: FqTtsVoice): void {
    if (fqAudioSession.ttsVoiceDownloading === voice.person) {
      return;
    }
    if (!voice.installed) {
      if (!fqAudioSession.downloadTtsVoice(voice.person)) {
        promptAction.showToast({ message: '暂时无法获取音色信息，请稍后重试', duration: 1500 });
      }
      return;
    }
    fqAudioSession.selectTtsVoice(voice.person);
  }

  /** 音色条点击（离线朗读）：未安装音色下载，已安装选中。 */
  private onTtsVoiceChipTap(person: number): void {
    let installed: boolean = false;
    for (const voice of fqAudioSession.ttsVoices) {
      if (voice.person === person) {
        installed = voice.installed;
        break;
      }
    }
    if (!installed) {
      if (!fqAudioSession.downloadTtsVoice(person)) {
        promptAction.showToast({ message: '暂时无法获取音色信息，请稍后重试', duration: 1500 });
      }
      return;
    }
    fqAudioSession.selectTtsVoice(person);
  }

  /** 音色条滚动到选中项（不排序，仅定位）。 */
  private scrollToneChipsToSelected(): void {
    const chips: FqAudioTone[] = this.toneChips();
    for (let i = 0; i < chips.length; i++) {
      if (this.toneChipSelected(chips[i])) {
        this.toneChipScroller.scrollToIndex(i, false);
        return;
      }
    }
  }

  private toneChipSelected(tone: FqAudioTone): boolean {
    if (fqAudioSession.ttsMode) {
      if (this.activeCastChip() !== null) {
        // 分角色朗读启用：仅分角色 chip 选中，引擎 chip 不显示选中（与声音面板一致）
        return tone.id === `${FQ_TTS_CAST_CHIP_PREFIX}${FqAppSettingsStore.getTtsCastId()}`;
      }
      if (this.activeTtsEngineId() !== FQ_TTS_SYSTEM_ENGINE_ID) {
        return tone.id === this.activeTtsEngineId();
      }
      return tone.id === `${fqAudioSession.ttsVoicePerson}`;
    }
    return fqAudioSession.hasFixedTone
      ? tone.id === fqAudioSession.bookId : tone.id === fqAudioSession.toneId;
  }

  /** 声音设置面板选中态。 */
  private voiceSelected(voice: FqAudioTone): boolean {
    return fqAudioSession.hasFixedTone
      ? voice.id === fqAudioSession.bookId : voice.id === fqAudioSession.toneId;
  }

  /** 离线朗读音色选中态。 */
  private ttsVoiceSelected(voice: FqTtsVoice): boolean {
    return voice.person === fqAudioSession.ttsVoicePerson;
  }

  /** 目录进度列：当前章显示百分比。 */
  private catalogProgressOf(index: number): string {
    if (index !== fqAudioSession.index) {
      return '';
    }
    if (fqAudioSession.ttsMode) {
      const progress: number = fqAudioSession.completed ? 1 : fqAudioSession.ttsProgress;
      return `${Math.round(progress * 100)}%`;
    }
    if (fqAudioSession.durationSec <= 0) {
      return '';
    }
    const percent: number = Math.min(100,
      Math.round((fqAudioSession.positionSec / fqAudioSession.durationSec) * 100));
    return `${percent}%`;
  }

  /** 更多面板的定时副标题。 */
  private sleepSummary(): string {
    if (fqAudioSession.sleepAtChapterEnd) {
      return '播完本章后停止';
    }
    if (fqAudioSession.sleepChapterRemaining > 0) {
      return `剩余 ${fqAudioSession.sleepChapterRemaining} 章后停止`;
    }
    if (fqAudioSession.sleepRemainingSec > 0) {
      return `剩余 ${Math.ceil(fqAudioSession.sleepRemainingSec / 60)} 分钟`;
    }
    return '未开启';
  }
}
