/**
 * 分角色朗读方案页（离线朗读-分角色朗读入口）：
 * - 方案列表：点选全局生效（radio），右侧箭头展开手风琴编辑区
 *   （旁白引擎、未指定角色随机音色、角色绑定引擎、添加角色），
 *   长按弹菜单重命名/分享配置/导出配置/删除；
 * - 批量管理：右上角按钮进入批量模式，勾选后底部操作栏全选/分享/导出/删除；
 * - 右上角「+」菜单：新建方案 / 本地导入配置文件；
 * - AI 说话人识别：端侧识别（Qwen3-4B 模型下载/管理入口）与
 *   在线识别（OpenAI 兼容接口地址/模型/密钥，全局共享）；
 * - 说明卡片。
 */

import { BusinessError } from '@kit.BasicServicesKit';
import { CommonNav } from '../../view/CommonNav';
import { FqTitleBarTwoMenusOptions, ROUTE_LLM_MODEL, ROUTE_VOICE_AI_RULES } from '../../model/FqNavModels';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { FqAppSettingsStore } from '../../core/FqAppSettingsStore';
import { fqAudioSession } from '../../core/FqAudioSession';
import { FqLlmModel, FQ_LLM_MODEL_QWEN3_4B } from '../../core/FqLlmModel';
import { FqHttpTts, FqHttpTtsAudio, FqHttpTtsEngine, FqHttpTtsTask,
  FQ_TTS_SYSTEM_ENGINE_ID, fqTtsVoiceAgeLabel } from '../../core/FqHttpTts';
import { FqTtsEngineStore } from '../../core/FqTtsEngineStore';
import { fqStoreBus, FqStoreBus } from '../../core/FqStoreBus';
import { FqVoiceCast, FqVoiceCastStore, FqVoiceAiConfig, FqVoiceAiAnalyzer, FqVoicePoolItem,
  FqVoiceRole, FqVoiceAnnotator, FQ_VOICE_CAST_MAX, FQ_VOICE_POOL_MAX, FQ_VOICE_ROLE_MAX,
  FQ_VOICE_NAME_MAX, fqEffectiveVoicePool, fqVoicePoolGender, fqEngineBoundByRole,
  fqVoiceMatchScore, fqVoiceEngineProfileText } from '../../core/FqVoiceCast';
import {
  FqVoiceAssignResult,
  fqAssignSummaryText,
  fqAutoAssignRoleEngines,
  fqHasAssignableVoice,
  fqMissingVoiceGender,
  fqReleaseRoleReservations,
} from '../../core/FqVoiceAutoAssign';
import { fqAssignVoiceEnginesWithRule } from '../../core/FqVoiceAiRules';
import { DialogManager } from '../../utils/DialogUtils';
import { FqShareKit } from '../../utils/share/FqShareKit';
import { FqVoiceCastImportResult, exportVoiceCastFile,
  importVoiceCastFile, voiceCastsSuspectSecret } from '../../utils/FqVoiceCastConfig';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { CommonSheet, FqSheetOptions } from '../../view/sheet/CommonSheet';
import { CommonBlur } from '../../view/CommonCom';
import { appState } from '../../entryability/AppState';
import { FqColorUtils } from '../../utils/FqColorUtils';
import { FqTtsPreviewPlayer } from './TtsEnginesPage';

/** 标题栏下方内容起始偏移。 */
const FQ_CASTS_TOP_INSET: number = 56;
/** 行内分割线左侧避让：行 padding 14 + 头像 34 + 间距 12。 */
const FQ_CASTS_ROW_DIVIDER_INSET: number = 60;
/** 右上角「+」菜单锚点（新建 / 本地导入）。 */
const FQ_CASTS_ADD_ANCHOR_ID: string = 'casts_add_title_anchor';
/** AI 识别方式行菜单锚点。 */
const FQ_AI_MODE_ANCHOR_ID: string = 'voice_ai_mode_anchor';
/** AI 识别模型行菜单锚点（本地模型服务拉取列表选择）。 */
const FQ_AI_MODEL_ANCHOR_ID: string = 'voice_ai_model_anchor';

/** 随机音色池 sheet 行快照（引擎 + 池内状态 + 已被角色占用的角色名）。 */
class FqVoicePoolRow {
  readonly engineId: string;
  readonly name: string;
  readonly enabled: boolean;
  readonly inPool: boolean;
  readonly gender: string;
  /** 已被某个角色占用时的角色显示名（空 = 未占用，可作为未指定角色随机音色）。 */
  readonly reservedLabel: string;
  /** 未加入音色池、但因 TTS 引擎已配置音色性别而自动参与。 */
  readonly auto: boolean;

  constructor(engineId: string, name: string, enabled: boolean, inPool: boolean,
    gender: string, reservedLabel: string = '', auto: boolean = false) {
    this.engineId = engineId;
    this.name = name;
    this.enabled = enabled;
    this.inPool = inPool;
    this.gender = gender;
    this.reservedLabel = reservedLabel;
    this.auto = auto;
  }
}

@ComponentV2
export struct VoiceCastsPage {
  private scroller: Scroller = new Scroller();
  /** store 版本总线（方案/引擎增删改实时刷新）。 */
  @Local storeBus: FqStoreBus = fqStoreBus;
  /** 方案列表快照（store 版本变化时刷新）。 */
  @Local casts: FqVoiceCast[] = [];
  /** 当前全局选中的方案 id（'' = 关闭分角色朗读）。 */
  @Local selectedCastId: string = '';
  /** 手风琴展开编辑中的方案 id（'' 无）。 */
  @Local expandedCastId: string = '';
  /** 正在试听的角色 key（castId_roleId，'' 无）。 */
  @Local previewingKey: string = '';
  /** 随机音色池 sheet 可见性。 */
  @Local poolSheetVisible: boolean = false;
  /** 池 sheet 打开中的方案 id（'' 无）。 */
  private poolSheetCastId: string = '';
  /** 池 sheet 行快照（每次改动重建，驱动 sheet 刷新）。 */
  @Local poolRowList: FqVoicePoolRow[] = [];
  /** 批量管理模式（右上角按钮进入，勾选删除方案）。 */
  @Local batchMode: boolean = false;
  /** 批量模式已勾选的方案 id。 */
  @Local selectedCastIds: string[] = [];
  /** 端侧识别模型已下载（AI 说话人识别-端侧行状态）。 */
  @Local llmInstalled: boolean = false;
  /** AI 识别方式快照（auto/llm/cloud/off，菜单选择后刷新行显示）。 */
  @Local aiMode: string = 'auto';
  /** 情绪朗读开关快照（默认关）。 */
  @Local aiEmotion: boolean = false;
  /** 逐章预识别开关快照（默认关；仅在线 AI 可用）。 */
  @Local aiPreAnnotate: boolean = false;
  /** 在线识别配置快照（store 版本变化时刷新，驱动接口地址/模型/密钥行显示）。 */
  @Local aiConfig: FqVoiceAiConfig = new FqVoiceAiConfig();
  /** 在线识别配置区展开态（接口地址/模型/密钥三行，默认收起）。 */
  @Local aiConfigExpanded: boolean = false;
  /** 在线识别连通状态：''=未检测 / 'testing' / 'ok' / 'fail'（驱动状态点与测试行）。 */
  @Local aiLinkStatus: string = '';
  /** 连通测试失败原因（手动测试 toast 展示）。 */
  @Local aiLinkError: string = '';
  /** 连通测试序号（配置变更/重复点击后丢弃过期回调）。 */
  private aiLinkSeq: number = 0;
  private previewPlayer: FqTtsPreviewPlayer = new FqTtsPreviewPlayer();

  aboutToAppear(): void {
    this.selectedCastId = FqAppSettingsStore.getTtsCastId();
    this.aiMode = FqVoiceCastStore.getAiConfig().mode;
    this.aiEmotion = FqVoiceCastStore.getAiConfig().emotionEnabled;
    this.aiPreAnnotate = FqVoiceCastStore.getAiConfig().preAnnotateEnabled;
    this.refresh();
    this.refreshLlmInstalled();
    this.testAiLink(true);
  }

  aboutToDisappear(): void {
    this.previewPlayer.stop();
    this.previewingKey = '';
  }

  @Monitor('storeBus.voiceCastVersion', 'storeBus.ttsEngineVersion')
  onCastStoreChange(): void {
    this.refresh();
  }

  build() {
    CommonNav({
      // 批量模式标题显示已选数（标题文本可实时刷新；菜单图标静态，规避 HDS 挂载期冻结）
      titleBarOp: FqTitleBarTwoMenusOptions(
        this.batchMode ? `已选 ${this.selectedCastIds.length} 项` : '分角色朗读',
        $r('sys.symbol.plus'), 'add', (): void => {
          this.openAddMenu();
        },
        $r('sys.symbol.list_bullet'), 'batch', (): void => {
          this.toggleBatchMode();
        }),
      scroller: this.scroller,
      // 从端侧识别模型页返回时刷新下载状态
      onShown: (): void => {
        this.refreshLlmInstalled();
      },
      // 批量模式中返回先退出批量，再次返回才退出页面
      backPressed: (): boolean => {
        if (this.batchMode) {
          this.exitBatchMode();
          return true;
        }
        return false;
      },
    }) {
      Stack({ alignContent: Alignment.Top }) {
        List({ space: 12 }) {
          ListItem() {
            this.SectionHeader('朗读方案')
          }
          ListItem() {
            this.CastsCard()
          }
          ListItem() {
            this.SectionHeader('AI 说话人识别')
          }
          ListItem() {
            this.AiCard()
          }
          ListItem() {
            this.SectionHeader('说明')
          }
          ListItem() {
            this.NoteCard()
          }
        }
      .width('100%')
      .height('100%')
      .padding({ left: 16, right: 16, top: 10 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .contentStartOffset(appState.topRect + FQ_CASTS_TOP_INSET)
      .contentEndOffset(appState.bottomRect + 24 + (this.batchMode ? 130 : 0))
      .bindSheet(this.poolSheetVisible, this.PoolSheetBuilder(),
        FqSheetOptions((): void => {
          this.closePoolSheet();
        }, 540))

        // 批量模式底部操作栏（TTS 引擎页批量底栏样式）
        if (this.batchMode) {
          Stack() {
            CommonBlur()

            Column({ space: 10 }) {
              Row() {
                Text(`已选 ${this.selectedCastIds.length} 项`)
                  .fontSize(13)
                  .fontColor($r('sys.color.font_secondary'))
                Blank()
                Text('取消')
                  .fontSize(16)
                  .fontColor($r('sys.color.font_secondary'))
                  .onClick((): void => {
                    this.exitBatchMode();
                  })
              }
              .width('100%')

              Row({ space: 8 }) {
                Button(this.allCastsSelected() ? '取消全选' : '全选')
                  .layoutWeight(1)
                  .height(36)
                  .fontSize(13)
                  .padding({ left: 4, right: 4 })
                  .fontWeight(FontWeight.Medium)
                  .borderRadius(10)
                  .backgroundColor($r('sys.color.comp_background_tertiary'))
                  .fontColor($r('sys.color.font_primary'))
                  .onClick((): void => {
                    this.toggleSelectAllCasts();
                  })
                Button('分享')
                  .layoutWeight(1)
                  .height(36)
                  .fontSize(13)
                  .padding({ left: 4, right: 4 })
                  .fontWeight(FontWeight.Medium)
                  .borderRadius(10)
                  .backgroundColor($r('sys.color.comp_background_tertiary'))
                  .fontColor($r('sys.color.font_primary'))
                  .onClick((): void => {
                    this.batchShareSelected();
                  })
                Button('导出')
                  .layoutWeight(1)
                  .height(36)
                  .fontSize(13)
                  .padding({ left: 4, right: 4 })
                  .fontWeight(FontWeight.Medium)
                  .borderRadius(10)
                  .backgroundColor($r('sys.color.comp_background_tertiary'))
                  .fontColor($r('sys.color.font_primary'))
                  .onClick((): void => {
                    this.batchExportSelected();
                  })
                Button('删除')
                  .layoutWeight(1)
                  .height(36)
                  .fontSize(13)
                  .padding({ left: 4, right: 4 })
                  .fontWeight(FontWeight.Medium)
                  .borderRadius(10)
                  .backgroundColor($r('sys.color.comp_background_tertiary'))
                  .fontColor($r('sys.color.font_primary'))
                  .onClick((): void => {
                    this.batchDeleteSelected();
                  })
              }
              .width('100%')
            }
            .width('100%')
            .position({ bottom: 0 })
            .padding({
              top: 14,
              left: 16,
              right: 16,
              bottom: appState.bottomRect,
            })
            .transition(TransitionEffect.OPACITY)
          }
          .width('100%')
          .layoutGravity(LocalizedAlignment.BOTTOM_END)
          .transition(TransitionEffect.move(TransitionEdge.BOTTOM)
            .animation({ duration: 300, curve: Curve.EaseOut }))
        }

        // 「+」菜单锚点（对齐标题栏 + 按钮：+ 在批量按钮左侧，右缘偏移一个菜单位 48 + 16）
        Row() {
          Column()
            .id(FQ_CASTS_ADD_ANCHOR_ID)
            .width(24)
            .height(24)
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ right: 64 })
        .margin({ top: appState.topRect + 16 })
      }
    }
  }

  /** 方案卡片：方案行（点选/长按菜单）+ 展开编辑区 + 空态提示。 */
  @Builder
  private CastsCard() {
    Column() {
      ForEach(this.casts, (cast: FqVoiceCast, index: number) => {
        if (index > 0) {
          this.RowDivider()
        }
        this.CastRow(cast)
        if (this.expandedCastId === cast.id && !this.batchMode) {
          this.CastEditArea(cast)
        }
      }, (cast: FqVoiceCast) => this.castKey(cast))
      if (this.casts.length === 0) {
        Column({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.person'))
            .fontSize(24)
            .fontColor([$r('sys.color.icon_tertiary')])
          Text('暂无朗读方案')
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
          Text('点右上角 + 按钮新建方案')
            .fontSize(11.5)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .width('100%')
        .padding({ top: 22, bottom: 22 })
        .alignItems(HorizontalAlign.Center)
      }
    }
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({
      width: 0.6,
      color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent,
    })
    .width('100%')
  }

  /** 单个方案行：头像 + 名称/副标题 + 选中圈 + 展开箭头（点行选中，长按菜单）。 */
  @Builder
  private CastRow(cast: FqVoiceCast) {
    Row({ space: 12 }) {
      Text(cast.name.length > 0 ? cast.name.substring(0, 1) : '案')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(appState.accentColor)
        .width(34)
        .height(34)
        .borderRadius(17)
        .textAlign(TextAlign.Center)
        .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.12))

      Column({ space: 3 }) {
        Text(cast.name)
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.castSubtitle(cast))
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.batchMode) {
        // 批量模式：勾选圈（TTS 引擎页批量样式）；仅进出批量模式带缩放淡入淡出，勾选切换即时
        Stack() {
          SymbolGlyph($r('sys.symbol.circle'))
            .fontSize(21)
            .fontColor([$r('sys.color.icon_tertiary')])
          if (this.isCastChecked(cast.id)) {
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
              .fontSize(21)
              .fontColor([appState.accentColor])
          }
        }
        .transition(TransitionEffect.OPACITY
          .combine(TransitionEffect.scale({ x: 0.6, y: 0.6 }))
          .animation({ duration: 180, curve: Curve.EaseOut }))
      } else {
        if (this.selectedCastId === cast.id) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(15)
            .fontColor([appState.accentColor])
        }

        SymbolGlyph(this.expandedCastId === cast.id
          ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_right'))
          .fontSize(13)
          .fontColor([$r('sys.color.icon_tertiary')])
          .onClick((): void => {
            this.toggleExpand(cast.id);
          })
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .alignItems(VerticalAlign.Center)
    .id(`cast_row_${cast.id}`)
    .onClick((): void => {
      if (this.batchMode) {
        this.toggleCastChecked(cast.id);
        return;
      }
      this.selectCast(cast);
    })
    .gesture(
      LongPressGesture({ repeat: false, duration: 400 })
        .onAction((): void => {
          if (!this.batchMode) {
            this.openCastMenu(cast);
          }
        })
    )
  }

  /** 方案展开编辑区：旁白引擎行 + 未指定角色随机音色行 + 角色行列表 + 添加角色行。 */
  @Builder
  private CastEditArea(cast: FqVoiceCast) {
    Column() {
      Divider()
        .strokeWidth(0.6)
        .color($r('sys.color.comp_divider'))
        .margin({ left: FQ_CASTS_ROW_DIVIDER_INSET, right: 12 })

      Row({ space: 10 }) {
        Text('旁白引擎')
          .fontSize(13)
          .fontColor($r('sys.color.font_primary'))
        Blank()
        Text(this.narratorLabel(cast))
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(12)
          .fontColor([$r('sys.color.icon_tertiary')])
      }
      .width('100%')
      .padding({ left: FQ_CASTS_ROW_DIVIDER_INSET, right: 14, top: 10, bottom: 10 })
      .alignItems(VerticalAlign.Center)
      .id(`cast_narrator_${cast.id}`)
      .onClick((): void => {
        this.openNarratorEngineMenu(cast);
      })

      Divider()
        .strokeWidth(0.6)
        .color($r('sys.color.comp_divider'))
        .margin({ left: FQ_CASTS_ROW_DIVIDER_INSET, right: 12 })

      // 未指定角色随机音色：固定在旁白引擎下方，点开音色池配置 sheet
      Row({ space: 10 }) {
        Text('未指定角色随机音色')
          .fontSize(13)
          .fontColor($r('sys.color.font_primary'))
        Blank()
        Text(this.poolCountText(cast))
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(12)
          .fontColor([$r('sys.color.icon_tertiary')])
      }
      .width('100%')
      .padding({ left: FQ_CASTS_ROW_DIVIDER_INSET, right: 14, top: 10, bottom: 10 })
      .alignItems(VerticalAlign.Center)
      .id(`cast_pool_${cast.id}`)
      .onClick((): void => {
        this.openPoolSheet(cast);
      })

      Divider()
        .strokeWidth(0.6)
        .color($r('sys.color.comp_divider'))
        .margin({ left: FQ_CASTS_ROW_DIVIDER_INSET, right: 12 })

      // 自动分配音色：按角色性别从音色池挑引擎，只填空位（手动绑定的角色不动）
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.wand_and_stars'))
          .fontSize(14)
          .fontColor([appState.accentColor])
        Text('自动分配音色')
          .fontSize(13)
          .fontColor(appState.accentColor)
        Blank()
        Text(this.assignHintOf(cast))
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(12)
          .fontColor([$r('sys.color.icon_tertiary')])
      }
      .width('100%')
      .padding({ left: FQ_CASTS_ROW_DIVIDER_INSET, right: 14, top: 10, bottom: 10 })
      .alignItems(VerticalAlign.Center)
      .id(`cast_assign_${cast.id}`)
      .onClick((): void => {
        void this.autoAssignVoices(cast);
      })
      if (this.poolWarningOf(cast).length > 0) {
        Text(this.poolWarningOf(cast))
          .fontSize(11)
          .lineHeight(16)
          .fontColor($r('sys.color.font_tertiary'))
          .width('100%')
          .padding({ left: FQ_CASTS_ROW_DIVIDER_INSET, right: 14, bottom: 8 })
      }

      ForEach(cast.roles, (role: FqVoiceRole, index: number) => {
        Divider()
          .strokeWidth(0.6)
          .color($r('sys.color.comp_divider'))
          .margin({ left: FQ_CASTS_ROW_DIVIDER_INSET, right: 12 })
        Row({ space: 10 }) {
          Text(role.name)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ minWidth: 56 })
          if (role.gender.length > 0) {
            Text(role.gender === 'male' ? '男' : '女')
              .fontSize(10)
              .fontColor(appState.accentColor)
              .padding({ left: 5, right: 5, top: 1.5, bottom: 1.5 })
              .borderRadius(4)
              .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.12))
          }
          if (role.age.length > 0) {
            Text(fqTtsVoiceAgeLabel(role.age))
              .fontSize(10)
              .fontColor(appState.accentColor)
              .padding({ left: 5, right: 5, top: 1.5, bottom: 1.5 })
              .borderRadius(4)
              .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.12))
          }
          if (role.tags.length > 0) {
            Text(role.tags.join('/'))
              .fontSize(9.5)
              .fontColor($r('sys.color.font_tertiary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: 90 })
          }
          if (role.manual) {
            Text('手动')
              .fontSize(9.5)
              .fontColor($r('sys.color.font_tertiary'))
              .padding({ left: 4, right: 4, top: 1, bottom: 1 })
              .borderRadius(4)
              .backgroundColor($r('sys.color.comp_background_tertiary'))
          }
          Blank()
          if (this.previewingKey === this.rolePreviewKey(cast.id, role.id)) {
            LoadingProgress()
              .width(15)
              .height(15)
              .color(appState.accentColor)
          }
          Text(this.roleEngineLabel(cast, role))
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(12)
          .fontColor([$r('sys.color.icon_tertiary')])
      }
      .width('100%')
      .padding({ left: FQ_CASTS_ROW_DIVIDER_INSET, right: 14, top: 10, bottom: 10 })
        .id(`cast_role_${cast.id}_${role.id}`)
        .onClick((): void => {
          this.openRoleEngineMenu(cast, role);
        })
        .gesture(
          LongPressGesture({ repeat: false, duration: 400 })
            .onAction((): void => {
              this.openRoleMenu(cast, role);
            })
        )
      }, (role: FqVoiceRole) =>
        `role_${cast.id}_${role.id}_${role.name}_${role.engineId}_${role.gender}_${role.age}`
        + `_${role.tags.join(',')}_${role.manual ? 1 : 0}`
        + `_${this.previewingKey === this.rolePreviewKey(cast.id, role.id) ? 1 : 0}`)

      Divider()
        .strokeWidth(0.6)
        .color($r('sys.color.comp_divider'))
        .margin({ left: FQ_CASTS_ROW_DIVIDER_INSET, right: 12 })

      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.plus'))
          .fontSize(14)
          .fontColor([appState.accentColor])
        Text('添加角色')
          .fontSize(13)
          .fontColor(appState.accentColor)
      }
      .width('100%')
      .padding({ left: FQ_CASTS_ROW_DIVIDER_INSET, right: 14, top: 10, bottom: 12 })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.addRole(cast);
      })
    }
    .width('100%')
  }

  /** AI 配置卡片：识别方式 + 端侧识别（模型下载入口）+ 在线识别（接口地址 / 模型 / 密钥）。 */
  @Builder
  private AiCard() {
    Column() {
      // 识别方式：自动 / 端侧优先 / 在线优先 / 关闭（菜单四选一）
      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.gearshape'))
          .fontSize(20)
          .fontColor([appState.accentColor])
        Column({ space: 3 }) {
          Text('识别方式')
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text(this.aiModeHintOf(this.aiMode))
            .fontSize(11.5)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Text(this.aiModeNameOf(this.aiMode))
          .fontSize(12.5)
          .fontColor($r('sys.color.font_secondary'))

        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(12)
          .fontColor([$r('sys.color.icon_tertiary')])
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)
      .id(FQ_AI_MODE_ANCHOR_ID)
      .onClick((): void => {
        this.openAiModeMenu();
      })

      Divider()
        .strokeWidth(0.6)
        .color($r('sys.color.comp_divider'))
        .margin({ left: 46, right: 12 })

      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.doc_text'))
          .fontSize(20)
          .fontColor([appState.accentColor])
        Column({ space: 3 }) {
          Text('AI规则')
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text('导入/管理AI识别规则与AI音色分配规则')
            .fontSize(11.5)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(14)
          .fontColor([$r('sys.color.icon_tertiary')])
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        NavPathUtils.push(ROUTE_VOICE_AI_RULES);
      })

      Divider()
        .strokeWidth(0.6)
        .color($r('sys.color.comp_divider'))
        .margin({ left: 46, right: 12 })

      // 情绪朗读（实验开关，默认关）：说话人归因同批多判情绪，带情绪风格的引擎按情绪换语气
      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.waveform_1'))
          .fontSize(20)
          .fontColor([appState.accentColor])
        Column({ space: 3 }) {
          Text('情绪朗读（实验）')
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text('支持情绪风格的引擎按情绪朗读；系统朗读不生效，默认关闭')
            .fontSize(11.5)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.aiEmotion })
          .selectedColor(appState.accentColor)
          .onChange((isOn: boolean): void => {
            this.saveEmotionEnabled(isOn);
          })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)

      Divider()
        .strokeWidth(0.6)
        .color($r('sys.color.comp_divider'))
        .margin({ left: 46, right: 12 })

      // 逐章预识别（默认关，仅在线 AI 可用）：开章先识别本章说话人，完成后预识别下一章
      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.clock'))
          .fontSize(20)
          .fontColor([appState.accentColor])
        Column({ space: 3 }) {
          Text('逐章预识别')
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text(this.aiPreAnnotateAvailable()
            ? '先按规则开播，AI识别本章后自动替换并预识别下一章；仅在线AI，会增加token消耗'
            : '仅支持在线识别，需先配置在线接口并选择自动/在线优先（端侧不支持）')
            .fontSize(11.5)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.aiPreAnnotate })
          .selectedColor(appState.accentColor)
          .enabled(this.aiPreAnnotateAvailable())
          .onChange((isOn: boolean): void => {
            this.savePreAnnotateEnabled(isOn);
          })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)

      Divider()
        .strokeWidth(0.6)
        .color($r('sys.color.comp_divider'))
        .margin({ left: 46, right: 12 })

      // 端侧识别：Qwen3-4B 模型下载/管理入口（跳转端侧识别模型页）
      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.wand_and_stars'))
          .fontSize(20)
          .fontColor([appState.accentColor])
        Column({ space: 3 }) {
          Text('端侧识别')
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text(this.llmInstalled
            ? 'Qwen3-4B · 已下载，本机离线识别'
            : 'Qwen3-4B · 未下载（约 2.3GB）')
            .fontSize(11.5)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(12)
          .fontColor([$r('sys.color.icon_tertiary')])
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        NavPathUtils.push(ROUTE_LLM_MODEL);
      })

      Divider()
        .strokeWidth(0.6)
        .color($r('sys.color.comp_divider'))
        .margin({ left: 46, right: 12 })

      // 在线识别：OpenAI 兼容接口配置（联网调用大模型）
      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.AI_wand_stars_and_cloud'))
          .fontSize(20)
          .fontColor([appState.accentColor])

        Column({ space: 3 }) {
          Text('在线识别')
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text('联网调用大模型，识别更准')
            .fontSize(11.5)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.aiConfig.configured()) {
          // 连通性状态点：绿 = 接口可用，红 = 未连通，灰 = 检测中/未检测
          Row({ space: 5 }) {
            Circle({ width: 7, height: 7 })
              .fill(this.aiLinkColor())
            Text(this.aiLinkText())
              .fontSize(11.5)
              .fontColor(this.aiLinkColor())
          }
          .alignItems(VerticalAlign.Center)
        }

        SymbolGlyph(this.aiConfigExpanded
          ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_right'))
          .fontSize(12)
          .fontColor([$r('sys.color.icon_tertiary')])
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.aiConfigExpanded = !this.aiConfigExpanded;
      })

      if (this.aiConfigExpanded) {
        this.AiCloudConfigArea()
      }
    }
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({
      width: 0.6,
      color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent,
    })
    .width('100%')
  }

  /** 在线识别展开配置区：接口地址 / 模型 / 密钥行（点在线识别行展开/收起）。 */
  @Builder
  private AiCloudConfigArea() {
    Divider()
        .strokeWidth(0.6)
        .color($r('sys.color.comp_divider'))
        .margin({ left: 46, right: 12 })

      Row({ space: 10 }) {
        Text('接口地址')
          .fontSize(13)
          .fontColor($r('sys.color.font_primary'))
        Blank()
        Text(this.aiFieldText('baseUrl'))
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '55%' })
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(12)
          .fontColor([$r('sys.color.icon_tertiary')])
      }
      .width('100%')
      .padding({ left: 46, right: 14, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.editAiField('baseUrl');
      })

      Divider()
        .strokeWidth(0.6)
        .color($r('sys.color.comp_divider'))
        .margin({ left: 46, right: 12 })

      Row({ space: 10 }) {
        Text('模型')
          .fontSize(13)
          .fontColor($r('sys.color.font_primary'))
        Blank()
        Text(this.aiFieldText('model'))
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '55%' })
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(12)
          .fontColor([$r('sys.color.icon_tertiary')])
      }
      .width('100%')
      .padding({ left: 46, right: 14, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)
      .id(FQ_AI_MODEL_ANCHOR_ID)
      .onClick((): void => {
        this.openAiModelPicker();
      })

      Divider()
        .strokeWidth(0.6)
        .color($r('sys.color.comp_divider'))
        .margin({ left: 46, right: 12 })

      Row({ space: 10 }) {
        Text('密钥')
          .fontSize(13)
          .fontColor($r('sys.color.font_primary'))
        Blank()
        Text(this.aiFieldText('apiKey'))
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(12)
          .fontColor([$r('sys.color.icon_tertiary')])
      }
      .width('100%')
      .padding({ left: 46, right: 14, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.editAiField('apiKey');
      })

      Divider()
        .strokeWidth(0.6)
        .color($r('sys.color.comp_divider'))
        .margin({ left: 46, right: 12 })

      // 连接测试：发一条极小对话请求验证接口/密钥/模型可用
      Row({ space: 10 }) {
        Text('连接测试')
          .fontSize(13)
          .fontColor($r('sys.color.font_primary'))
        Blank()
        Row({ space: 5 }) {
          Circle({ width: 7, height: 7 })
            .fill(this.aiLinkColor())
          Text(this.aiLinkText())
            .fontSize(11.5)
            .fontColor(this.aiLinkColor())
        }
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .padding({ left: 46, right: 14, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.testAiLink(false);
      })
  }

  /** 说明卡片。 */
  @Builder
  private NoteCard() {
    Column({ space: 8 }) {
      this.NoteText('分角色朗读：为方案配置旁白与角色朗读引擎，选中方案后离线朗读按说话人切换音色。引号内的对白由角色音色朗读，引导语与叙述由旁白朗读；角色名需与正文中人名一致（如「林枫」），同一角色的多个称呼可用分号隔开（如「张幼微;幼微」）共用音色，识别「林枫说道」「林枫：」等模式，独立成段的引号对白会联系上下文（前后说话人、对话轮替）自动归属。')
      this.NoteText('角色性别与年龄段：长按角色设置性别/年龄段后，正文中「他说道：」「她问道：」等代词引导语会按性别归属到最近提及的对应角色；「女子说道」「老者叹道」等性别泛称引导语会为对白就近匹配音色；AI 识别或角色识别会补充年龄段与特点标签，角色绑定音色与自动分配按「性别 → 年龄段 → 特点标签」匹配推荐；「他们说」「众人喊道」等多人群戏对白不归属，由旁白朗读。')
      this.NoteText('未指定角色随机音色：未识别到角色的对白从可用音色中随机挑选朗读；已启用且在 TTS 引擎页长按设置过男/女声的引擎会自动参与（无需在音色池勾选），并按「他说/她说」性别提示就近匹配；音色池内仍可手动勾选引擎并覆盖性别标签。AI 识别出说话人时按其性别匹配，未配置角色的同一人物同章内保持同一音色。')
      this.NoteText('角色引擎失效时自动回落旁白引擎；旁白可设为跟随全局朗读引擎。分角色朗读仅对离线朗读（文字朗读）生效，使用 httpTTS 引擎需联网。修改方案后立即生效。')
      this.NoteText('AI 说话人识别（可选）：识别方式选自动时在线优先（未配置接口走端侧）、端侧优先仅本机识别不上传正文、在线优先仅调云端接口、关闭则只用规则匹配。端侧识别在本机运行 Qwen3-4B 识别模型，不联网、不上传正文，需先下载约 2.3GB 模型（进入端侧识别页下载）；在线识别配置 OpenAI 兼容接口后逐段识别对白说话人，联网调用大模型，识别更准。未配置或识别失败自动回退规则匹配；接口地址填到 /v1 层级，如 https://api.example.com/v1。填本机/局域网模型服务（如电脑上的 LM Studio、Ollama，形如 http://ip:端口/v1）时无需密钥，模型列表自动获取直接选择。「情绪朗读（实验）」开启后说话人识别会同批判定对白情绪，仅对声明了情绪风格（styles，可在引擎「语气」里配置）的在线引擎生效，系统朗读与未声明风格的引擎按默认语气朗读。「逐章预识别」开启后，每次开章先按规则匹配开播（不卡顿），在线 AI 识别本章完成后自动热替换为 AI 结果，并预识别下一章，仅支持在线识别（端侧不支持），会明显增加在线 AI 接口的 token 消耗。')
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(14)
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({
      width: 0.6,
      color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent,
    })
  }

  /** 说明段落文本（统一样式）。 */
  @Builder
  private NoteText(message: string) {
    Text(message)
      .fontSize(12.5)
      .fontColor($r('sys.color.font_secondary'))
      .lineHeight(19)
      .width('100%')
  }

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

  @Builder
  private RowDivider() {
    Divider()
      .strokeWidth(0.6)
      .color($r('sys.color.comp_divider'))
      .margin({ left: FQ_CASTS_ROW_DIVIDER_INSET, right: 12 })
  }

  private refresh(): void {
    this.casts = FqVoiceCastStore.all().slice();
    this.selectedCastId = FqAppSettingsStore.getTtsCastId();
    this.aiConfig = FqVoiceCastStore.getAiConfig();
    if (this.expandedCastId.length > 0 && FqVoiceCastStore.byId(this.expandedCastId) === null) {
      this.expandedCastId = '';
    }
    // 列表变化后清掉已不存在的勾选（批量模式删除后保持勾选有效）
    if (this.batchMode) {
      const alive: string[] = [];
      for (const id of this.selectedCastIds) {
        if (FqVoiceCastStore.byId(id) !== null) {
          alive.push(id);
        }
      }
      this.selectedCastIds = alive;
    }
  }

  /** 刷新端侧识别模型下载状态（进入页面/从模型页返回时）。 */
  private refreshLlmInstalled(): void {
    FqLlmModel.isInstalled(getContext(this), FQ_LLM_MODEL_QWEN3_4B).then((ok: boolean): void => {
      this.llmInstalled = ok;
    });
  }

  /** 方案行 ForEach key：字段摘要 + 选中/展开态（任一变化重建行）。 */
  private castKey(cast: FqVoiceCast): string {
    const roleParts: string[] = [];
    for (const role of cast.roles) {
      roleParts.push(`${role.id}.${role.name}.${role.engineId}.${role.gender}`
        + `.${role.age}.${role.tags.join(',')}.${role.manual ? 1 : 0}`);
    }
    return `cast_${cast.id}_${cast.name}_${cast.narratorEngineId}_${cast.pool.length}_${roleParts.join('-')}`
      + `_${this.selectedCastId === cast.id ? 1 : 0}_${this.expandedCastId === cast.id ? 1 : 0}`
      + `_${FqVoiceCastStore.booksOfCast(cast.id).length}`;
  }

  private castSubtitle(cast: FqVoiceCast): string {
    const books: string[] = FqVoiceCastStore.booksOfCast(cast.id);
    const used: string = books.length > 0 ? ` · 用于 ${books.length} 本书` : '';
    return `旁白：${this.narratorLabel(cast)} · ${cast.roles.length} 个角色${used}`;
  }

  /** 有效音色数量文案（方案音色池 + 已配置男/女声的已启用引擎）。 */
  private poolCountText(cast: FqVoiceCast): string {
    const count: number = fqEffectiveVoicePool(cast).length;
    return count > 0 ? `可用音色 ${count} 个` : '未配置';
  }

  /** 自动分配入口右侧提示：待分配角色数 / 已分配 / 池未配置或被角色占满。 */
  private assignHintOf(cast: FqVoiceCast): string {
    if (!fqHasAssignableVoice(cast)) {
      return fqEffectiveVoicePool(cast).length > 0
        ? '音色池音色已全部分给角色' : '先给 TTS 引擎设置音色性别';
    }
    let pending: number = 0;
    for (const role of cast.roles) {
      if (!role.manual && role.engineId.length === 0) {
        pending += 1;
      }
    }
    return pending > 0 ? `${pending} 个角色待分配` : '已分配';
  }

  /** 音色池告警文案（缺同性别音色 / 未标注性别），无问题时返回空串。 */
  private poolWarningOf(cast: FqVoiceCast): string {
    const pool: FqVoicePoolItem[] = fqEffectiveVoicePool(cast);
    if (pool.length === 0 || !fqHasAssignableVoice(cast)) {
      return '';
    }
    const missing: string = fqMissingVoiceGender(cast);
    if (missing === 'male') {
      return '可用音色缺少男声，男角色将跟随旁白';
    }
    if (missing === 'female') {
      return '可用音色缺少女声，女角色将跟随旁白';
    }
    for (const item of pool) {
      if (item.reservedBy.length === 0 && !fqEngineBoundByRole(cast, item.engineId)
        && fqVoicePoolGender(item).length > 0) {
        return '';
      }
    }
    return '音色未标注性别，自动分配无法按性别匹配（可在 TTS 引擎页长按设置男/女声）';
  }

  /** 按角色性别自动分配音色（若启用 AI 分配规则则按规则由 AI 分配后兜底；只填空位）。 */
  private async autoAssignVoices(cast: FqVoiceCast): Promise<void> {
    if (!fqHasAssignableVoice(cast)) {
      this.getUIContext().getPromptAction().showToast({
        message: '请先长按 TTS 引擎设置音色参数（性别/年龄段/特点），或在「未指定角色随机音色」里添加引擎',
        duration: 2000,
      });
      return;
    }
    const result: FqVoiceAssignResult =
      await fqAssignVoiceEnginesWithRule(cast, '', getContext(this));
    if (!result.hasChanges()) {
      this.getUIContext().getPromptAction().showToast({
        message: result.unassigned > 0
          ? `没有可用同性别音色，${result.unassigned} 个角色跟随旁白`
          : '没有需要分配的角色',
        duration: 1800,
      });
      return;
    }
    this.saveCast(cast);
    this.getUIContext().getPromptAction().showToast({
      message: fqAssignSummaryText(result),
      duration: 2000,
    });
  }

  /** 旁白引擎显示名。 */
  private narratorLabel(cast: FqVoiceCast): string {
    if (cast.narratorEngineId.length === 0) {
      return '跟随全局';
    }
    const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(cast.narratorEngineId);
    if (engine === null) {
      return '引擎已删除';
    }
    return engine.enabled ? engine.name : `${engine.name}（已停用）`;
  }

  /** 角色引擎显示名。 */
  private roleEngineLabel(cast: FqVoiceCast, role: FqVoiceRole): string {
    if (role.engineId.length === 0) {
      return '跟随旁白';
    }
    const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(role.engineId);
    if (engine === null) {
      return '引擎已删除';
    }
    return engine.enabled ? engine.name : `${engine.name}（停用）`;
  }

  /** AI 配置行显示文案（读快照，store 版本变化时刷新）。 */
  private aiFieldText(field: string): string {
    if (field === 'baseUrl') {
      return this.aiConfig.baseUrl.length > 0 ? this.aiConfig.baseUrl : '未配置';
    }
    if (field === 'model') {
      return this.aiConfig.model.length > 0 ? this.aiConfig.model : '未配置';
    }
    return this.aiConfig.apiKey.length > 0 ? '已设置' : '未设置';
  }

  /** 在线识别接口是否本机/局域网模型服务（ip:端口 形式；隐藏密钥行，模型改为列表选择）。 */
  private aiIsLocalServer(): boolean {
    return FqVoiceAiConfig.isLocalBaseUrl(this.aiConfig.baseUrl);
  }

  /** 连通状态显示名。 */
  private aiLinkText(): string {
    if (this.aiLinkStatus === 'testing') {
      return '检测中';
    }
    if (this.aiLinkStatus === 'ok') {
      return '已连通';
    }
    if (this.aiLinkStatus === 'fail') {
      return '未连通';
    }
    return '未检测';
  }

  /** 连通状态颜色：绿 = 接口可用，红 = 未连通，灰 = 检测中/未检测。 */
  private aiLinkColor(): ResourceColor {
    if (this.aiLinkStatus === 'ok') {
      return '#FF10B981';
    }
    if (this.aiLinkStatus === 'fail') {
      return '#FFF43F5E';
    }
    return $r('sys.color.font_tertiary');
  }

  /** 识别方式显示名（mode → 菜单/行标签）。 */
  private aiModeNameOf(mode: string): string {
    if (mode === 'llm') {
      return '端侧优先';
    }
    if (mode === 'cloud') {
      return '在线优先';
    }
    if (mode === 'off') {
      return '关闭';
    }
    return '自动';
  }

  /** 识别方式行副文案（说明当前档行为）。 */
  private aiModeHintOf(mode: string): string {
    if (mode === 'llm') {
      return '仅本机 Qwen3-4B 识别，不上传正文';
    }
    if (mode === 'cloud') {
      return '仅在线接口识别，需先配置下方接口';
    }
    if (mode === 'off') {
      return '仅规则匹配，不调用 AI';
    }
    return '在线优先，未配置接口时走端侧';
  }

  /** 识别方式菜单（自动 / 端侧优先 / 在线优先 / 关闭，当前档高亮）。 */
  private openAiModeMenu(): void {
    const modes: string[] = ['auto', 'llm', 'cloud', 'off'];
    const items: FqMenuItem[] = [];
    for (const mode of modes) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = this.aiModeNameOf(mode);
      item.selected = this.aiMode === mode;
      const picked: string = mode;
      item.onAction = (): void => {
        this.saveAiMode(picked);
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_AI_MODE_ANCHOR_ID, items);
  }

  /** 逐章预识别是否可用：须在线接口已配置且识别方式为自动/在线优先（端侧不支持）。 */
  private aiPreAnnotateAvailable(): boolean {
    const config: FqVoiceAiConfig = this.aiConfig;
    return config.configured() && (this.aiMode === 'auto' || this.aiMode === 'cloud');
  }

  /** 保存逐章预识别开关（仅在线 AI；开启时提醒会增加 token 消耗）。 */
  private savePreAnnotateEnabled(enabled: boolean): void {
    if (this.aiPreAnnotate === enabled) {
      return;
    }
    if (enabled && !this.aiPreAnnotateAvailable()) {
      this.getUIContext().getPromptAction().showToast({
        message: '逐章预识别仅支持在线识别，请先配置在线接口并选择自动或在线优先',
        duration: 2000,
      });
      return;
    }
    const config: FqVoiceAiConfig = FqVoiceCastStore.getAiConfig();
    const next: FqVoiceAiConfig = new FqVoiceAiConfig(config.baseUrl, config.apiKey,
      config.model, config.mode, config.emotionEnabled, enabled);
    FqVoiceCastStore.setAiConfig(next);
    this.aiConfig = next;
    this.aiPreAnnotate = enabled;
    this.getUIContext().getPromptAction().showToast({
      message: enabled ? '已开启逐章预识别，在线识别会增加token消耗' : '已关闭逐章预识别',
      duration: 1800,
    });
  }

  /** 保存识别方式：生效方案立即重标注（缓存键含识别方式，切档即重跑识别）。 */
  private saveAiMode(mode: string): void {
    if (this.aiMode === mode) {
      return;
    }
    const config: FqVoiceAiConfig = FqVoiceCastStore.getAiConfig();
    const keepPre: boolean = (mode === 'llm' || mode === 'off') ? false : config.preAnnotateEnabled;
    const next: FqVoiceAiConfig =
      new FqVoiceAiConfig(config.baseUrl, config.apiKey, config.model, mode, this.aiEmotion, keepPre);
    FqVoiceCastStore.setAiConfig(next);
    this.aiConfig = next;
    this.aiMode = mode;
    this.aiPreAnnotate = keepPre;
    fqAudioSession.refreshTtsCast();
    this.getUIContext().getPromptAction()
      .showToast({ message: `识别方式：${this.aiModeNameOf(mode)}`, duration: 1200 });
  }

  /** 保存情绪朗读开关（开关变化即重标注：缓存键含情绪开关）。 */
  private saveEmotionEnabled(enabled: boolean): void {
    if (this.aiEmotion === enabled) {
      return;
    }
    const config: FqVoiceAiConfig = FqVoiceCastStore.getAiConfig();
    const next: FqVoiceAiConfig = new FqVoiceAiConfig(config.baseUrl, config.apiKey,
      config.model, config.mode, enabled, config.preAnnotateEnabled);
    FqVoiceCastStore.setAiConfig(next);
    this.aiConfig = next;
    this.aiEmotion = enabled;
    fqAudioSession.refreshTtsCast();
    let message: string = enabled ? '已开启情绪朗读' : '已关闭情绪朗读';
    if (enabled && !this.anyEngineSupportsEmotion()) {
      message = '已开启情绪朗读，但当前启用引擎未声明情绪风格，暂不会生效（长按引擎可配置语气）';
    }
    this.getUIContext().getPromptAction().showToast({ message: message, duration: 1800 });
  }

  /** 引擎是否声明了情绪风格（styles 的 value/label 含情绪关键词）。 */
  private engineSupportsEmotion(engine: FqHttpTtsEngine): boolean {
    const keys: string[] = ['angry', 'cheer', 'happy', 'sad', 'surpris', 'fear', 'whisper',
      '怒', '悲', '难过', '开心', '高兴', '惊', '恐惧', '害怕', '低语', '轻声'];
    for (const style of engine.styles) {
      const hay: string = `${style.value} ${style.label}`.toLowerCase();
      for (const key of keys) {
        if (hay.indexOf(key) >= 0) {
          return true;
        }
      }
    }
    return false;
  }

  private anyEngineSupportsEmotion(): boolean {
    for (const engine of FqTtsEngineStore.all()) {
      if (engine.enabled && this.engineSupportsEmotion(engine)) {
        return true;
      }
    }
    return false;
  }

  private rolePreviewKey(castId: string, roleId: string): string {
    return `${castId}_${roleId}`;
  }

  /** 点选方案：全局生效（再点已选方案 = 展开编辑区）。 */
  private selectCast(cast: FqVoiceCast): void {
    if (this.selectedCastId === cast.id) {
      this.toggleExpand(cast.id);
      return;
    }
    fqAudioSession.selectTtsCast(cast.id);
    this.selectedCastId = cast.id;
    this.getUIContext().getPromptAction()
      .showToast({ message: '已启用分角色朗读', duration: 1200 });
  }

  private toggleExpand(castId: string): void {
    this.expandedCastId = this.expandedCastId === castId ? '' : castId;
  }

  /** 新建方案：先弹窗输入名称（默认「方案N」，留空回退默认名），确认后创建并展开编辑。 */
  private createCast(): void {
    if (this.casts.length >= FQ_VOICE_CAST_MAX) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '方案数量已达上限', duration: 1500 });
      return;
    }
    let name: string = `方案${this.casts.length + 1}`;
    const used: Set<string> = new Set<string>();
    for (const cast of this.casts) {
      used.add(cast.name);
    }
    let serial: number = this.casts.length + 1;
    while (used.has(name)) {
      serial += 1;
      name = `方案${serial}`;
    }
    const defaultName: string = name;
    DialogManager.InputTextField('新建方案', defaultName, '输入方案名称',
      '建好后展开方案可绑定旁白与角色引擎', (value: string): void => {
        const finalName: string = value.length === 0 ? defaultName : value;
        const cast: FqVoiceCast =
          new FqVoiceCast(FqVoiceCastStore.newId('cast'),
            finalName.substring(0, FQ_VOICE_NAME_MAX), '', []);
        if (!FqVoiceCastStore.put(cast)) {
          this.getUIContext().getPromptAction()
            .showToast({ message: '方案数量已达上限', duration: 1500 });
          return;
        }
        this.expandedCastId = cast.id;
      }, '创建');
  }

  /** 保存方案变更（persist + 版本总线刷新）；编辑的是当前生效方案时
   *  重解析重标注当前章（加/改角色、换引擎立即生效）。 */
  private saveCast(cast: FqVoiceCast): void {
    FqVoiceCastStore.put(cast);
    if (cast.id === FqAppSettingsStore.getTtsCastId()) {
      fqAudioSession.refreshTtsCast();
    }
  }

  /** 长按方案：重命名 / 分享 / 导出 / 删除菜单。 */
  private openCastMenu(cast: FqVoiceCast): void {
    const items: FqMenuItem[] = [];
    const renameItem: FqMenuItem = new FqMenuItem();
    renameItem.label = '重命名';
    renameItem.icon = $r('sys.symbol.square_and_pencil');
    renameItem.onAction = (): void => {
      this.renameCast(cast);
    };
    items.push(renameItem);
    const shareItem: FqMenuItem = new FqMenuItem();
    shareItem.label = '分享配置';
    shareItem.icon = $r('sys.symbol.share');
    shareItem.onAction = (): void => {
      this.shareCasts([cast]);
    };
    items.push(shareItem);
    const exportItem: FqMenuItem = new FqMenuItem();
    exportItem.label = '导出配置';
    exportItem.icon = $r('sys.symbol.square_and_arrow_down');
    exportItem.onAction = (): void => {
      this.exportCasts([cast]);
    };
    items.push(exportItem);
    const deleteItem: FqMenuItem = new FqMenuItem();
    deleteItem.label = '删除';
    deleteItem.icon = $r('sys.symbol.trash');
    deleteItem.onAction = (): void => {
      this.confirmDeleteCast(cast);
    };
    items.push(deleteItem);
    FqMenu.open(this.getUIContext(), `cast_row_${cast.id}`, items);
  }

  private renameCast(cast: FqVoiceCast): void {
    DialogManager.InputTextField('重命名方案', cast.name, '输入方案名称', '', (value: string): void => {
      const name: string = value.trim();
      if (name.length === 0) {
        return;
      }
      cast.name = name.substring(0, FQ_VOICE_NAME_MAX);
      this.saveCast(cast);
    });
  }

  private confirmDeleteCast(cast: FqVoiceCast): void {
    DialogManager.ShowConfirm('删除方案', `确定删除「${cast.name}」？删除后不可恢复。`,
      '删除', (): void => {
        if (this.selectedCastId === cast.id) {
          fqAudioSession.selectTtsCast('');
        }
        FqVoiceCastStore.remove(cast.id);
        this.getUIContext().getPromptAction().showToast({ message: '已删除', duration: 1000 });
      });
  }

  /** 进入/退出批量模式（右上角按钮切换，进入收起展开区并清空勾选）。 */
  private toggleBatchMode(): void {
    if (this.batchMode) {
      this.exitBatchMode();
      return;
    }
    this.batchMode = true;
    this.selectedCastIds = [];
    this.expandedCastId = '';
    if (this.poolSheetVisible) {
      this.closePoolSheet();
    }
  }

  /** 退出批量模式并清空勾选。 */
  private exitBatchMode(): void {
    this.batchMode = false;
    this.selectedCastIds = [];
  }

  /** 方案是否已勾选（批量模式）。 */
  private isCastChecked(id: string): boolean {
    return this.selectedCastIds.indexOf(id) >= 0;
  }

  /** 勾选/取消勾选方案（批量模式）。 */
  private toggleCastChecked(id: string): void {
    const index: number = this.selectedCastIds.indexOf(id);
    if (index >= 0) {
      this.selectedCastIds.splice(index, 1);
    } else {
      this.selectedCastIds.push(id);
    }
  }

  /** 是否已全选（批量模式）。 */
  private allCastsSelected(): boolean {
    return this.casts.length > 0 && this.selectedCastIds.length === this.casts.length;
  }

  /** 全选/取消全选（批量模式）。 */
  private toggleSelectAllCasts(): void {
    if (this.allCastsSelected()) {
      this.selectedCastIds = [];
      return;
    }
    this.selectedCastIds = this.casts.map((cast: FqVoiceCast): string => cast.id);
  }

  /** 批量删除勾选的方案（确认弹窗；删除启用中的方案自动关闭分角色朗读）。 */
  private batchDeleteSelected(): void {
    if (this.selectedCastIds.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '请先勾选要删除的方案', duration: 1500 });
      return;
    }
    const ids: string[] = this.selectedCastIds.slice();
    const count: number = ids.length;
    DialogManager.ShowConfirm('删除方案', `确定删除选中的 ${count} 个方案？删除后不可恢复。`,
      '删除', (): void => {
        if (ids.indexOf(FqAppSettingsStore.getTtsCastId()) >= 0) {
          fqAudioSession.selectTtsCast('');
        }
        if (this.poolSheetVisible && this.poolSheetCastId.length > 0
          && ids.indexOf(this.poolSheetCastId) >= 0) {
          this.closePoolSheet();
        }
        for (const id of ids) {
          FqVoiceCastStore.remove(id);
        }
        this.exitBatchMode();
        this.getUIContext().getPromptAction()
          .showToast({ message: `已删除 ${count} 个方案`, duration: 1000 });
      });
  }

  /** 右上角「+」菜单：新建方案 / 本地导入配置文件。 */
  private openAddMenu(): void {
    const items: FqMenuItem[] = [];
    const createItem: FqMenuItem = new FqMenuItem();
    createItem.label = '新建方案';
    createItem.icon = $r('sys.symbol.plus');
    createItem.onAction = (): void => {
      this.createCast();
    };
    items.push(createItem);
    const importItem: FqMenuItem = new FqMenuItem();
    importItem.label = '本地导入（配置文件）';
    importItem.icon = $r('sys.symbol.doc_plaintext');
    importItem.onAction = (): void => {
      this.importCastsFromFile();
    };
    items.push(importItem);
    FqMenu.open(this.getUIContext(), FQ_CASTS_ADD_ANCHOR_ID, items);
  }

  /** 批量分享勾选的方案（配置链接，不含引擎密钥）。 */
  private batchShareSelected(): void {
    if (this.selectedCastIds.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '请先勾选要分享的方案', duration: 1500 });
      return;
    }
    this.shareCasts(this.selectedCasts());
  }

  /** 批量导出勾选的方案（单文件保存，含所选方案与引用引擎）。 */
  private batchExportSelected(): void {
    if (this.selectedCastIds.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '请先勾选要导出的方案', duration: 1500 });
      return;
    }
    this.exportCasts(this.selectedCasts());
  }

  /** 勾选中的方案实体快照。 */
  private selectedCasts(): FqVoiceCast[] {
    const casts: FqVoiceCast[] = [];
    for (const id of this.selectedCastIds) {
      const cast: FqVoiceCast | null = FqVoiceCastStore.byId(id);
      if (cast !== null) {
        casts.push(cast);
      }
    }
    return casts;
  }

  /** 分享方案配置链接（引擎疑似写死密钥先确认；面板拉起失败提示）。 */
  private shareCasts(casts: FqVoiceCast[]): void {
    if (casts.length === 0) {
      return;
    }
    this.confirmIfSuspectSecret(casts, (): void => {
      if (!FqShareKit.shareVoiceCasts(casts)) {
        this.getUIContext().getPromptAction()
          .showToast({ message: '分享面板拉起失败', duration: 1500 });
      }
    });
  }

  /** 导出方案配置文件（引擎疑似写死密钥先确认；取消静默，成功/失败提示）。 */
  private exportCasts(casts: FqVoiceCast[]): void {
    if (casts.length === 0) {
      return;
    }
    this.confirmIfSuspectSecret(casts, (): void => {
      exportVoiceCastFile(getContext(this), casts)
        .then((fileName: string | null): void => {
          if (fileName === null) {
            return;
          }
          this.getUIContext().getPromptAction()
            .showToast({ message: `已导出「${fileName}」`, duration: 1500 });
        })
        .catch((error: BusinessError): void => {
          this.getUIContext().getPromptAction().showToast({
            message: error.message.length > 0 ? error.message : '导出失败，请重试',
            duration: 2000,
          });
        });
    });
  }

  /** 引擎地址/请求头/请求体疑似写死密钥时弹确认（声明密钥已置空，只拦写死值）。 */
  private confirmIfSuspectSecret(casts: FqVoiceCast[], proceed: () => void): void {
    if (!voiceCastsSuspectSecret(casts)) {
      proceed();
      return;
    }
    DialogManager.ShowConfirm('引擎疑似携带密钥',
      '所选方案引用的引擎在地址、请求头或请求体中疑似写死了密钥，'
      + '分享/导出会随配置一并带出，存在泄露风险。确定继续吗？',
      '仍然继续', proceed);
  }

  /** 本地导入方案配置文件（选择器；取消静默，导入结果/失败提示）。 */
  private importCastsFromFile(): void {
    importVoiceCastFile(getContext(this))
      .then((result: FqVoiceCastImportResult | null): void => {
        if (result === null) {
          return;
        }
        this.toastImportResult(result);
      })
      .catch((error: BusinessError): void => {
        this.getUIContext().getPromptAction().showToast({
          message: error.message.length > 0 ? error.message : '导入失败，请重试',
          duration: 2000,
        });
      });
  }

  /** 导入结果提示（方案数 + 新增引擎数；同 id 方案重复导入为覆盖更新）。 */
  private toastImportResult(result: FqVoiceCastImportResult): void {
    let message: string;
    if (result.castCount > 0) {
      message = `已导入 ${result.castCount} 个方案`;
      if (result.engineCount > 0) {
        message += `，新增 ${result.engineCount} 个朗读引擎`;
      }
    } else {
      message = '方案已在列表或数量已达上限';
    }
    this.getUIContext().getPromptAction()
      .showToast({ message: message, duration: 1800 });
  }

  /** 随机音色池配置半模态（引擎多选 + 性别标签，改动即存实时生效）。 */
  @Builder
  private PoolSheetBuilder() {
    CommonSheet({
      sheetTitle: '未指定角色随机音色',
      showClose: true,
      closeClick: (): void => {
        this.closePoolSheet();
      },
    }) {
      this.PoolSheetContent()
    }
  }

  @Builder
  private PoolSheetContent() {
    Column() {
      Text(this.poolSheetHint())
        .fontSize(12)
        .fontColor($r('sys.color.font_secondary'))
        .lineHeight(18)
        .padding({ left: 20, right: 20, top: 2 })
      Text('已加入音色池的引擎，点右侧标签可切换男/女；未勾选但已在 TTS 引擎页设置男/女声的引擎会自动参与')
        .fontSize(12)
        .fontColor('#FFEF4444')
        .lineHeight(18)
        .padding({ left: 20, right: 20, top: 2 })
      List({ space: 2 }) {
        ForEach(this.poolRowList, (row: FqVoicePoolRow) => {
          ListItem() {
            this.PoolEngineRow(row)
          }
        }, (row: FqVoicePoolRow) =>
          `pool_${row.engineId}_${row.inPool ? 1 : 0}_${row.auto ? 1 : 0}_${row.gender}`
          + `_${row.enabled ? 1 : 0}_${row.reservedLabel}`)
        if (this.poolRowList.length === 0) {
          ListItem() {
            Text('暂无启用的朗读引擎，请先在 TTS 引擎页添加并启用')
              .fontSize(12)
              .fontColor($r('sys.color.font_tertiary'))
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 24, bottom: 24 })
          }
        }
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
  }

  /** 池内引擎行：勾选圈 + 引擎名 + 性别 chip（点行勾选/移除，点 chip 循环性别）。 */
  @Builder
  private PoolEngineRow(row: FqVoicePoolRow) {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.circle'))
          .fontSize(21)
          .fontColor([$r('sys.color.icon_tertiary')])
        if (row.inPool || row.auto) {
          SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
            .fontSize(21)
            .fontColor([appState.accentColor])
        }
      }
      Text(row.name)
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      if (row.reservedLabel.length > 0) {
        Text(`已用于 ${row.reservedLabel}`)
          .fontSize(10.5)
          .fontColor($r('sys.color.font_tertiary'))
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(6)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
      } else if (row.inPool) {
        Text(this.poolGenderLabel(row.gender))
          .fontSize(11)
          .fontColor(appState.accentColor)
          .padding({ left: 9, right: 9, top: 3, bottom: 3 })
          .borderRadius(10)
          .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.12))
          .onClick((): void => {
            this.cyclePoolGender(row.engineId);
          })
      } else if (row.auto && row.gender.length > 0) {
        Text(`自动 · ${this.poolGenderLabel(row.gender)}`)
          .fontSize(10.5)
          .fontColor($r('sys.color.font_secondary'))
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(6)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .borderRadius(12)
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      if (row.reservedLabel.length > 0) {
        this.getUIContext().getPromptAction().showToast({
          message: `该音色已分配给「${row.reservedLabel}」，先在角色里改为「跟随旁白」即可释放`,
          duration: 2000,
        });
        return;
      }
      this.togglePoolEngine(row.engineId);
    })
  }

  /** sheet 打开时池配置说明文案。 */
  private poolSheetHint(): string {
    const cast: FqVoiceCast | null = this.poolSheetCast();
    const count: number = cast === null ? 0 : fqEffectiveVoicePool(cast).length;
    return `未识别到角色的对白将从有效音色中随机挑选朗读（当前 ${count} 个）；`
      + '已启用且在 TTS 引擎页设置男/女声的引擎会自动参与；已被角色拿走的音色不再参与随机。';
  }

  private openPoolSheet(cast: FqVoiceCast): void {
    this.poolSheetCastId = cast.id;
    this.rebuildPoolRows();
    this.poolSheetVisible = true;
  }

  private closePoolSheet(): void {
    this.poolSheetVisible = false;
    this.poolSheetCastId = '';
    this.poolRowList = [];
  }

  private poolSheetCast(): FqVoiceCast | null {
    if (this.poolSheetCastId.length === 0) {
      return null;
    }
    return FqVoiceCastStore.byId(this.poolSheetCastId);
  }

  /** 重建池 sheet 行快照：启用引擎全列（含池内状态）+ 池内停用/已删引擎行。 */
  private rebuildPoolRows(): void {
    const cast: FqVoiceCast | null = this.poolSheetCast();
    const rows: FqVoicePoolRow[] = [];
    if (cast !== null) {
      for (const engine of FqTtsEngineStore.all()) {
        if (!engine.enabled) {
          continue;
        }
        let inPool: boolean = false;
        let gender: string = '';
        let reservedLabel: string = '';
        for (const item of cast.pool) {
          if (item.engineId === engine.id) {
            inPool = true;
            gender = fqVoicePoolGender(item);
            reservedLabel = this.reservedRoleLabel(cast, item.reservedBy);
            break;
          }
        }
        if (!inPool) {
          gender = engine.voiceGender;
        }
        if (reservedLabel.length === 0) {
          reservedLabel = this.roleBoundLabel(cast, engine.id);
        }
        const auto: boolean = !inPool && engine.voiceGender.length > 0;
        rows.push(new FqVoicePoolRow(engine.id, engine.name, true, inPool, gender,
          reservedLabel, auto));
      }
      for (const item of cast.pool) {
        const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(item.engineId);
        if (engine !== null && engine.enabled) {
          continue;
        }
        const label: string = engine === null ? '已删除引擎' : `${engine.name}（未启用）`;
        rows.push(new FqVoicePoolRow(item.engineId, label, false, true, item.gender,
          this.reservedRoleLabel(cast, item.reservedBy)));
      }
    }
    this.poolRowList = rows;
  }

  /** 池条目占用角色显示名（'' = 未占用）。 */
  private reservedRoleLabel(cast: FqVoiceCast, roleId: string): string {
    if (roleId.length === 0) {
      return '';
    }
    const role: FqVoiceRole | null = cast.findRole(roleId);
    if (role === null) {
      return '';
    }
    const aliases: string[] = FqVoiceAnnotator.roleAliases(role);
    return aliases.length > 0 ? aliases[0] : role.name;
  }

  /** 引擎已被某角色绑定时的角色显示名（'' = 未被绑定）。 */
  private roleBoundLabel(cast: FqVoiceCast, engineId: string): string {
    for (const role of cast.roles) {
      if (role.engineId === engineId) {
        const aliases: string[] = FqVoiceAnnotator.roleAliases(role);
        return aliases.length > 0 ? aliases[0] : role.name;
      }
    }
    return '';
  }

  /** 点行切换池内成员（池内停用/已删引擎仅剩移除路径）。 */
  private togglePoolEngine(engineId: string): void {
    const cast: FqVoiceCast | null = this.poolSheetCast();
    if (cast === null) {
      return;
    }
    const next: FqVoicePoolItem[] = [];
    let found: boolean = false;
    for (const item of cast.pool) {
      if (item.engineId === engineId) {
        found = true;
      } else {
        next.push(item);
      }
    }
    if (!found) {
      if (next.length >= FQ_VOICE_POOL_MAX) {
        this.getUIContext().getPromptAction()
          .showToast({ message: '音色池数量已达上限', duration: 1200 });
        return;
      }
      next.push(new FqVoicePoolItem(engineId, ''));
    }
    cast.pool = next;
    this.saveCast(cast);
    this.rebuildPoolRows();
  }

  /** 点 chip 循环性别标签：未设置 → 男 → 女 → 未设置。 */
  private cyclePoolGender(engineId: string): void {
    const cast: FqVoiceCast | null = this.poolSheetCast();
    if (cast === null) {
      return;
    }
    const next: FqVoicePoolItem[] = [];
    for (const item of cast.pool) {
      if (item.engineId === engineId) {
        const gender: string = item.gender === '' ? 'male'
          : (item.gender === 'male' ? 'female' : '');
        next.push(new FqVoicePoolItem(item.engineId, gender));
      } else {
        next.push(item);
      }
    }
    cast.pool = next;
    this.saveCast(cast);
    this.rebuildPoolRows();
  }

  private poolGenderLabel(gender: string): string {
    if (gender === 'male') {
      return '男';
    }
    if (gender === 'female') {
      return '女';
    }
    return '未设置';
  }

  /** 旁白引擎菜单：跟随全局 + 引擎列表。 */
  private openNarratorEngineMenu(cast: FqVoiceCast): void {
    const items: FqMenuItem[] = [];
    const followItem: FqMenuItem = new FqMenuItem();
    followItem.label = '跟随全局朗读引擎';
    followItem.selected = cast.narratorEngineId.length === 0;
    if (followItem.selected) {
      followItem.endIcon = $r('sys.symbol.checkmark');
    }
    followItem.onAction = (): void => {
      cast.narratorEngineId = '';
      this.saveCast(cast);
    };
    items.push(followItem);
    for (const engine of FqTtsEngineStore.all()) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = engine.name;
      item.selected = engine.id === cast.narratorEngineId;
      if (item.selected) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      if (!engine.enabled) {
        item.label = `${engine.name}（未启用）`;
        item.enabled = false;
        item.disabledHint = '引擎未启用，请先在引擎管理页启用';
      } else {
        item.onAction = (): void => {
          cast.narratorEngineId = engine.id;
          this.saveCast(cast);
        };
      }
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), `cast_narrator_${cast.id}`, items);
  }

  /** 角色绑定音色菜单：按性别→年龄段→特点标签匹配排序/推荐（精确匹配优先，逐级回退）。 */
  private openRoleEngineMenu(cast: FqVoiceCast, role: FqVoiceRole): void {
    const items: FqMenuItem[] = [];
    const followItem: FqMenuItem = new FqMenuItem();
    followItem.label = '跟随旁白引擎';
    followItem.selected = role.engineId.length === 0;
    if (followItem.selected) {
      followItem.endIcon = $r('sys.symbol.checkmark');
    }
    followItem.onAction = (): void => {
      role.engineId = '';
      // 手工选择「跟随旁白」也算手工绑定，自动分配不再改动；并释放池音色占用
      role.manual = true;
      fqReleaseRoleReservations(cast, role.id);
      this.saveCast(cast);
    };
    items.push(followItem);
    const engines: FqHttpTtsEngine[] = FqTtsEngineStore.all().slice();
    engines.sort((a: FqHttpTtsEngine, b: FqHttpTtsEngine): number =>
      this.roleEngineSortScore(role, b) - this.roleEngineSortScore(role, a));
    for (const engine of engines) {
      const item: FqMenuItem = new FqMenuItem();
      const profileText: string = fqVoiceEngineProfileText(engine);
      const recommended: boolean = this.roleEngineRecommended(role, engine);
      const emotionSuffix: string = this.engineSupportsEmotion(engine) ? ' · 支持情绪' : '';
      item.label = `${recommended ? '推荐 · ' : ''}${engine.name}`
        + `${profileText.length > 0 ? ` · ${profileText}` : ''}${emotionSuffix}`;
      item.selected = engine.id === role.engineId;
      if (item.selected) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      if (!engine.enabled) {
        item.label = `${engine.name}（未启用）`;
        item.enabled = false;
        item.disabledHint = '引擎未启用，请先在引擎管理页启用';
      } else {
        item.onAction = (): void => {
          role.engineId = engine.id;
          role.manual = true;
          fqReleaseRoleReservations(cast, role.id);
          this.saveCast(cast);
        };
      }
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), `cast_role_${cast.id}_${role.id}`, items);
  }

  /** 角色音色菜单排序分（停用引擎排最后；性别 100 / 年龄段 20 / 命中标签 5）。 */
  private roleEngineSortScore(role: FqVoiceRole, engine: FqHttpTtsEngine): number {
    if (!engine.enabled) {
      return -1000;
    }
    return fqVoiceMatchScore(role.gender, role.age, role.tags, engine);
  }

  /** 角色音色菜单推荐标记：性别命中且年龄段命中（角色未填年龄则仅看性别）。 */
  private roleEngineRecommended(role: FqVoiceRole, engine: FqHttpTtsEngine): boolean {
    if (!engine.enabled || role.gender.length === 0 || engine.voiceGender !== role.gender) {
      return false;
    }
    return role.age.length === 0 || engine.voiceAge === role.age;
  }

  /** 长按角色：试听 / 重命名 / 性别 / 删除菜单。 */
  private openRoleMenu(cast: FqVoiceCast, role: FqVoiceRole): void {
    const items: FqMenuItem[] = [];
    const previewItem: FqMenuItem = new FqMenuItem();
    previewItem.label = '试听';
    previewItem.icon = $r('sys.symbol.play_fill');
    previewItem.onAction = (): void => {
      this.previewRole(cast, role);
    };
    items.push(previewItem);
    const renameItem: FqMenuItem = new FqMenuItem();
    renameItem.label = '重命名';
    renameItem.icon = $r('sys.symbol.square_and_pencil');
    renameItem.onAction = (): void => {
      this.renameRole(cast, role);
    };
    items.push(renameItem);
    const genderItem: FqMenuItem = new FqMenuItem();
    genderItem.label = '性别';
    genderItem.subItems = this.genderMenuItems(cast, role);
    items.push(genderItem);
    const ageItem: FqMenuItem = new FqMenuItem();
    ageItem.label = '年龄段';
    ageItem.subItems = this.ageMenuItems(cast, role);
    items.push(ageItem);
    const deleteItem: FqMenuItem = new FqMenuItem();
    deleteItem.label = '删除';
    deleteItem.icon = $r('sys.symbol.trash');
    deleteItem.onAction = (): void => {
      this.deleteRole(cast, role);
    };
    items.push(deleteItem);
    FqMenu.open(this.getUIContext(), `cast_role_${cast.id}_${role.id}`, items);
  }

  /** 角色性别子菜单（代词归属用：「他/她说」按性别归属最近提及角色）。 */
  private genderMenuItems(cast: FqVoiceCast, role: FqVoiceRole): FqMenuItem[] {
    const items: FqMenuItem[] = [];
    const options: string[] = ['male', 'female', ''];
    const labels: string[] = ['男', '女', '未设置'];
    for (let i: number = 0; i < options.length; i++) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = labels[i];
      item.selected = role.gender === options[i];
      if (item.selected) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      const gender: string = options[i];
      item.onAction = (): void => {
        this.setRoleGender(cast, role, gender);
      };
      items.push(item);
    }
    return items;
  }

  /** 角色年龄段子菜单（音色匹配用：小孩/年轻/中年/老人）。 */
  private ageMenuItems(cast: FqVoiceCast, role: FqVoiceRole): FqMenuItem[] {
    const items: FqMenuItem[] = [];
    const options: string[] = ['', 'child', 'young', 'middle', 'elder'];
    for (const option of options) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = fqTtsVoiceAgeLabel(option);
      item.selected = role.age === option;
      if (item.selected) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      item.onAction = (): void => {
        role.age = FqVoiceRole.clampAge(option);
        this.saveCast(cast);
        this.getUIContext().getPromptAction().showToast({
          message: option.length === 0 ? '已清除年龄段' : `年龄段已设为${fqTtsVoiceAgeLabel(option)}`,
          duration: 1000,
        });
      };
      items.push(item);
    }
    return items;
  }

  private setRoleGender(cast: FqVoiceCast, role: FqVoiceRole, gender: string): void {
    role.gender = FqVoiceRole.clampGender(gender);
    this.saveCast(cast);
    this.getUIContext().getPromptAction().showToast({
      message: gender.length === 0 ? '已清除性别' : `性别已设为${gender === 'male' ? '男' : '女'}`,
      duration: 1000,
    });
  }

  private renameRole(cast: FqVoiceCast, role: FqVoiceRole): void {
    DialogManager.InputTextField('重命名角色', role.name, '输入角色名',
      '与正文中人名一致，如「林枫」；多个称呼用分号隔开（如「张幼微;幼微」）共用同一音色',
      (value: string): void => {
        const name: string = value.trim();
        if (name.length === 0) {
          return;
        }
        role.name = name.substring(0, FQ_VOICE_NAME_MAX);
        this.saveCast(cast);
      });
  }

  private deleteRole(cast: FqVoiceCast, role: FqVoiceRole): void {
    const next: FqVoiceRole[] = [];
    for (const item of cast.roles) {
      if (item.id !== role.id) {
        next.push(item);
      }
    }
    cast.roles = next;
    fqReleaseRoleReservations(cast, role.id);
    this.saveCast(cast);
    this.getUIContext().getPromptAction().showToast({ message: '已删除角色', duration: 1000 });
  }

  /** 添加角色（重名校验 + 上限校验）。 */
  private addRole(cast: FqVoiceCast): void {
    if (cast.roles.length >= FQ_VOICE_ROLE_MAX) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '角色数量已达上限', duration: 1500 });
      return;
    }
    DialogManager.InputTextField('添加角色', '', '输入角色名',
      '与正文中人名一致，如「林枫」；多个称呼用分号隔开（如「张幼微;幼微」）共用同一音色',
      (value: string): void => {
        const name: string = value.trim();
        if (name.length === 0) {
          return;
        }
        const aliases: string[] = FqVoiceAnnotator.roleAliases(
          new FqVoiceRole('', name, ''));
        for (const role of cast.roles) {
          const existing: string[] = FqVoiceAnnotator.roleAliases(role);
          for (const alias of aliases) {
            if (existing.indexOf(alias) >= 0) {
              this.getUIContext().getPromptAction()
                .showToast({ message: '角色已存在', duration: 1500 });
              return;
            }
          }
        }
        if (cast.roles.length >= FQ_VOICE_ROLE_MAX) {
          this.getUIContext().getPromptAction()
            .showToast({ message: '角色数量已达上限', duration: 1500 });
          return;
        }
        cast.roles.push(new FqVoiceRole(FqVoiceCastStore.newId('role'),
          name.substring(0, FQ_VOICE_NAME_MAX), ''));
        this.saveCast(cast);
      }, '添加');
  }

  /** 角色实际朗读引擎（角色绑定 → 旁白 → 全局；均不可用 null）。 */
  private roleEngine(cast: FqVoiceCast, role: FqVoiceRole): FqHttpTtsEngine | null {
    if (role.engineId.length > 0) {
      const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(role.engineId);
      return engine !== null && engine.enabled ? engine : null;
    }
    if (cast.narratorEngineId.length > 0) {
      const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(cast.narratorEngineId);
      return engine !== null && engine.enabled ? engine : null;
    }
    const globalId: string = FqAppSettingsStore.getTtsEngineId();
    if (globalId !== FQ_TTS_SYSTEM_ENGINE_ID) {
      const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(globalId);
      return engine !== null && engine.enabled ? engine : null;
    }
    return null;
  }

  /** 试听角色引擎音色（合成固定短句 → 临时渲染器播放）。 */
  private previewRole(cast: FqVoiceCast, role: FqVoiceRole): void {
    const key: string = this.rolePreviewKey(cast.id, role.id);
    if (this.previewingKey === key) {
      this.previewPlayer.stop();
      this.previewingKey = '';
      return;
    }
    if (this.previewingKey.length > 0) {
      this.previewPlayer.stop();
      this.previewingKey = '';
    }
    const engine: FqHttpTtsEngine | null = this.roleEngine(cast, role);
    if (engine === null) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '无可用的在线朗读引擎', duration: 1500 });
      return;
    }
    this.previewingKey = key;
    const task: FqHttpTtsTask = new FqHttpTtsTask();
    FqHttpTts.synthesize(engine, FqHttpTts.previewText(), FqAppSettingsStore.getTtsRate(), task)
      .then((audioData: FqHttpTtsAudio): Promise<void> => {
        if (this.previewingKey !== key) {
          return Promise.resolve();
        }
        return this.previewPlayer.play(audioData);
      })
      .then((): void => {
        if (this.previewingKey === key) {
          this.previewingKey = '';
        }
      })
      .catch((error: BusinessError): void => {
        if (this.previewingKey === key) {
          this.previewingKey = '';
        }
        this.getUIContext().getPromptAction().showToast({
          message: error.message.length > 0 ? error.message : '试听失败，请稍后重试',
          duration: 2000,
        });
      });
  }

  /** 编辑 AI 配置单字段（接口地址 / 模型 / 密钥）：标题、占位与说明按字段区分。 */
  private editAiField(field: string): void {
    const config: FqVoiceAiConfig = FqVoiceCastStore.getAiConfig();
    let title: string = '接口地址';
    let initial: string = config.baseUrl;
    let placeholder: string = 'https://api.example.com/v1';
    let hint: string = '支持 OpenAI、DeepSeek、Kimi、通义千问、智谱、豆包等 OpenAI 兼容接口，地址填到 /v1 层级即可；填本机/局域网模型服务（如电脑上的 LM Studio、Ollama，形如 http://ip:端口/v1）时无需密钥，模型列表可自动获取';
    if (field === 'model') {
      title = '识别模型';
      initial = config.model;
      placeholder = 'gpt-4o-mini';
      hint = '识别对白说话人所用的对话模型，任意 OpenAI 兼容模型均可，模型越强归属越准';
    } else if (field === 'apiKey') {
      title = 'API 密钥';
      initial = config.apiKey;
      placeholder = 'sk-...';
      hint = '识别请求以 Bearer 方式携带密钥，仅保存在本机，随本机备份导出';
    }
    DialogManager.InputTextField(title, initial, placeholder, hint, (value: string): void => {
      const next: FqVoiceAiConfig =
        new FqVoiceAiConfig(config.baseUrl, config.apiKey, config.model, config.mode,
        config.emotionEnabled, config.preAnnotateEnabled);
      if (field === 'baseUrl') {
        next.baseUrl = value;
      } else if (field === 'model') {
        next.model = value;
      } else {
        next.apiKey = value;
      }
      FqVoiceCastStore.setAiConfig(next);
      this.aiConfig = next;
      this.testAiLink(true);
      this.getUIContext().getPromptAction()
        .showToast({ message: '已保存', duration: 1000 });
    });
  }

  /** 模型行点击：本机/局域网模型服务 → 拉取模型列表菜单选择；云端接口 → 手动输入。 */
  private openAiModelPicker(): void {
    if (!this.aiIsLocalServer()) {
      this.editAiField('model');
      return;
    }
    this.getUIContext().getPromptAction()
      .showToast({ message: '正在获取模型列表…', duration: 1500 });
    FqVoiceAiAnalyzer.listModels(this.aiConfig)
      .then((models: string[]): void => {
        if (models.length === 0) {
          this.getUIContext().getPromptAction().showToast({
            message: '未获取到模型，请手动填写', duration: 1800 });
          this.editAiField('model');
          return;
        }
        this.openAiModelMenu(models);
      })
      .catch((error: BusinessError): void => {
        this.getUIContext().getPromptAction().showToast({
          message: `获取模型列表失败：${error.message}`, duration: 2000 });
        this.editAiField('model');
      });
  }

  /** 本地模型列表菜单（当前模型高亮，末项「手动输入」兜底）。 */
  private openAiModelMenu(models: string[]): void {
    const items: FqMenuItem[] = [];
    for (const model of models) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = model;
      item.selected = this.aiConfig.model === model;
      const picked: string = model;
      item.onAction = (): void => {
        this.saveAiModel(picked);
      };
      items.push(item);
    }
    const manual: FqMenuItem = new FqMenuItem();
    manual.label = '手动输入模型名';
    manual.onAction = (): void => {
      this.editAiField('model');
    };
    items.push(manual);
    FqMenu.open(this.getUIContext(), FQ_AI_MODEL_ANCHOR_ID, items);
  }

  /** 保存识别模型（本地模型菜单选择）。 */
  private saveAiModel(model: string): void {
    if (this.aiConfig.model === model) {
      return;
    }
    const next: FqVoiceAiConfig =
      new FqVoiceAiConfig(this.aiConfig.baseUrl, this.aiConfig.apiKey, model,
        this.aiConfig.mode, this.aiEmotion, this.aiConfig.preAnnotateEnabled);
    FqVoiceCastStore.setAiConfig(next);
    this.aiConfig = next;
    this.testAiLink(true);
    this.getUIContext().getPromptAction()
      .showToast({ message: '已保存', duration: 1000 });
  }

  /** 测试在线识别连通性（silent=true 进入页面/保存后静默检测，不弹结果 toast）。 */
  private testAiLink(silent: boolean): void {
    if (!this.aiConfig.configured()) {
      this.aiLinkStatus = '';
      this.aiLinkError = '';
      if (!silent) {
        this.getUIContext().getPromptAction().showToast({
          message: '请先填写接口地址与模型', duration: 1500 });
      }
      return;
    }
    if (this.aiLinkStatus === 'testing') {
      return;
    }
    this.aiLinkSeq += 1;
    const seq: number = this.aiLinkSeq;
    this.aiLinkStatus = 'testing';
    this.aiLinkError = '';
    const config: FqVoiceAiConfig = this.aiConfig;
    FqVoiceAiAnalyzer.testConnection(config)
      .then((): void => {
        if (seq !== this.aiLinkSeq) {
          return;
        }
        this.aiLinkStatus = 'ok';
        if (!silent) {
          this.getUIContext().getPromptAction().showToast({
            message: '连接成功，识别接口可用', duration: 1500 });
        }
      })
      .catch((error: BusinessError): void => {
        if (seq !== this.aiLinkSeq) {
          return;
        }
        this.aiLinkStatus = 'fail';
        this.aiLinkError = error.message;
        if (!silent) {
          this.getUIContext().getPromptAction().showToast({
            message: `连接失败：${this.aiLinkError}`, duration: 2500 });
        }
      });
  }
}
