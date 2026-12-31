/**
 * TTS 引擎管理页（设置-TTS 引擎入口）：
 * - 引擎列表：httpTTS 在线朗读引擎（legado JSON 导入）+ 内置 Edge 引擎，
 *   点选全局生效，长按弹菜单试听/启停/删除；
 * - 系统朗读：系统朗读引擎（小艺语音），始终可用；
 * - 导入：右上角 + 按钮打开菜单——粘贴/手动输入、导入本地 JSON 文件、
 *   网络导入（输入网址）、恢复内置 Edge 引擎；
 * - 批量管理：右上角按钮进入批量模式，勾选后底部操作栏全选/启停/删除。
 */

import audio from '@ohos.multimedia.audio';
import http from '@ohos.net.http';
import { BusinessError } from '@kit.BasicServicesKit';
import { picker, fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { CommonNav } from '../../view/CommonNav';
import { FqTitleBarThreeMenusOptions, ROUTE_VOICE_CASTS } from '../../model/FqNavModels';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { FqAppSettingsStore } from '../../core/FqAppSettingsStore';
import { fqAudioSession, FqAudioSession } from '../../core/FqAudioSession';
import { FqHttpTts, FqHttpTtsAudio, FqHttpTtsEngine, FqHttpTtsTask,
  FQ_TTS_SYSTEM_ENGINE_ID, fqTtsIsBuiltinEdgeId, FqTtsStyleOption,
  fqTtsVoiceGenderLabel, fqTtsVoiceAgeLabel, fqTtsVoiceProfileSummary,
  fqTtsVoiceTagsClamp, FQ_TTS_VOICE_TAG_MAX_COUNT } from '../../core/FqHttpTts';
import { FqTtsEngineStore } from '../../core/FqTtsEngineStore';
import { FqVoiceCast, FqVoiceCastStore } from '../../core/FqVoiceCast';
import { fqStoreBus, FqStoreBus } from '../../core/FqStoreBus';
import { DialogManager } from '../../utils/DialogUtils';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { CommonBlur } from '../../view/CommonCom';
import { CommonSheet, FqSheetOptions } from '../../view/sheet/CommonSheet';
import { appState } from '../../entryability/AppState';
import { FqColorUtils } from '../../utils/FqColorUtils';

/** 标题栏下方内容起始偏移。 */
const FQ_ENGINES_TOP_INSET: number = 56;
/** 行内分割线左侧避让：行 padding 14 + 头像 34 + 间距 12。 */
const FQ_ENGINES_ROW_DIVIDER_INSET: number = 60;
/** 导入菜单锚点（标题栏右上角按钮，菜单位置跟随按钮）。 */
const TTS_IMPORT_TITLE_ANCHOR_ID: string = 'tts_import_title_anchor';
/** 音色参数编辑器性别选项（'' = 未标注）。 */
const VOICE_GENDER_OPTIONS: string[] = ['', 'male', 'female'];
/** 音色参数编辑器年龄段选项（'' = 未标注）。 */
const VOICE_AGE_OPTIONS: string[] = ['', 'child', 'young', 'middle', 'elder'];
/** 音色特点常用标签（chips 多选，也可自由输入添加）。 */
const COMMON_VOICE_TAGS: string[] = ['沉稳', '甜美', '威严', '活泼', '磁性', '播音腔', '温柔', '清亮'];

/** 一次性试听播放器：合成 PCM → 临时 AudioRenderer 播完即释放（不经 fqAudioSession）。 */
export class FqTtsPreviewPlayer {
  private renderer: audio.AudioRenderer | null = null;

  /** 停止试听并释放渲染器。 */
  stop(): void {
    const renderer: audio.AudioRenderer | null = this.renderer;
    this.renderer = null;
    if (renderer !== null) {
      try {
        renderer.stop();
      } catch (error) {
        // 未启动/已停止等异常忽略
      }
      renderer.release().catch((): void => {
      });
    }
  }

  /** 播放一段合成 PCM（播完/超时自动释放；stop 可随时打断）。 */
  async play(audioData: FqHttpTtsAudio): Promise<void> {
    this.stop();
    const samplingRate: audio.AudioSamplingRate | null =
      FqAudioSession.samplingRateOf(audioData.sampleRate);
    const channelMask: audio.AudioChannel | null =
      FqAudioSession.channelMaskOf(audioData.channels);
    if (samplingRate === null || channelMask === null) {
      throw new Error('引擎音频格式不受支持');
    }
    const streamInfo: audio.AudioStreamInfo = {
      samplingRate: samplingRate,
      channels: channelMask,
      sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
      encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW,
    };
    const rendererInfo: audio.AudioRendererInfo = {
      usage: audio.StreamUsage.STREAM_USAGE_MUSIC,
      rendererFlags: 0,
    };
    const options: audio.AudioRendererOptions = {
      streamInfo: streamInfo,
      rendererInfo: rendererInfo,
    };
    const renderer: audio.AudioRenderer = await audio.createAudioRenderer(options);
    this.renderer = renderer;
    try {
      await renderer.start();
      if (this.renderer !== renderer) {
        return;
      }
      await renderer.write(audioData.pcm);
      const totalFrames: number = Math.floor(audioData.pcm.byteLength
        / (audioData.channels * 2));
      const deadline: number = Date.now() + (totalFrames / audioData.sampleRate) * 1000 + 8000;
      while (this.renderer === renderer) {
        let playedFrames: number = 0;
        try {
          playedFrames = renderer.getAudioTimestampInfoSync().framePos;
        } catch (error) {
          playedFrames = 0;
        }
        if (playedFrames >= totalFrames || Date.now() > deadline) {
          break;
        }
        await FqTtsPreviewPlayer.sleep(150);
      }
    } finally {
      this.stop();
    }
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void): void => {
      setTimeout(resolve, ms);
    });
  }
}

@ComponentV2
export struct TtsEnginesPage {
  private scroller: Scroller = new Scroller();
  /** store 版本总线（导入/启停/删除实时刷新）。 */
  @Local storeBus: FqStoreBus = fqStoreBus;
  /** 引擎列表快照（store 版本变化时刷新）。 */
  @Local engines: FqHttpTtsEngine[] = [];
  /** 当前全局选中引擎 id（归一后；'system' 系统朗读）。 */
  @Local selectedEngineId: string = FQ_TTS_SYSTEM_ENGINE_ID;
  /** 正在试听的引擎 id（'' 无）。 */
  @Local previewingId: string = '';
  /** 网络导入进行中（防重复触发）。 */
  @Local netImporting: boolean = false;
  /** 批量管理模式（右上角按钮进入，勾选删除引擎）。 */
  @Local batchMode: boolean = false;
  /** 批量模式已勾选的引擎 id。 */
  @Local selectedEngineIds: string[] = [];
  /** 分角色朗读入口副标题（当前方案名 / 未开启；从方案管理页返回时随版本刷新）。 */
  @Local activeCastLabel: string = '按说话人切换朗读音色 · 未开启';
  /** 音色参数编辑 sheet 可见性。 */
  @Local voiceSheetVisible: boolean = false;
  /** 正在编辑音色参数的引擎 id（'' 无）。 */
  private voiceSheetEngineId: string = '';
  /** 编辑中：性别快照。 */
  @Local editVoiceGender: string = '';
  /** 编辑中：年龄段快照。 */
  @Local editVoiceAge: string = '';
  /** 编辑中：特点标签快照。 */
  @Local editVoiceTags: string[] = [];
  /** 编辑中：自定义标签输入框。 */
  @Local tagInput: string = '';
  private previewPlayer: FqTtsPreviewPlayer = new FqTtsPreviewPlayer();

  aboutToAppear(): void {
    this.selectedEngineId = this.normalizeEngineId(FqAppSettingsStore.getTtsEngineId());
    this.activeCastLabel = this.computeCastLabel();
    this.refresh();
  }

  aboutToDisappear(): void {
    this.previewPlayer.stop();
    this.previewingId = '';
  }

  @Monitor('storeBus.ttsEngineVersion')
  onEngineStoreChange(): void {
    this.refresh();
  }

  @Monitor('storeBus.voiceCastVersion')
  onVoiceCastChange(): void {
    this.activeCastLabel = this.computeCastLabel();
  }

  build() {
    CommonNav({
      // 批量模式标题显示已选数（标题文本可实时刷新；菜单图标静态，规避 HDS 挂载期冻结）
      titleBarOp: FqTitleBarThreeMenusOptions(
        this.batchMode ? `已选 ${this.selectedEngineIds.length} 项` : 'TTS 引擎',
        $r('sys.symbol.plus'), 'import', (): void => {
          this.openImportMenu(TTS_IMPORT_TITLE_ANCHOR_ID);
        },
        $r('sys.symbol.list_bullet'), 'batch', (): void => {
          this.toggleBatchMode();
        },
        $r('sys.symbol.person_badge_waveform'), 'cast', (): void => {
          NavPathUtils.push(ROUTE_VOICE_CASTS);
        }),
      scroller: this.scroller,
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
            this.SectionHeader('在线引擎（httpTTS）')
          }
          ListItem() {
            this.EngineCard()
          }
          ListItem() {
            this.SectionHeader('系统朗读')
          }
          ListItem() {
            this.SystemCard()
          }
          ListItem() {
            this.SectionHeader('分角色朗读')
          }
          ListItem() {
            this.VoiceCastCard()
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
        .contentStartOffset(appState.topRect + FQ_ENGINES_TOP_INSET)
        // 底部避让统一走 contentEndOffset（含原 padding 底部留白 40），沉浸模式底部无内容色块
        .contentEndOffset(appState.bottomRect + 24 + (this.batchMode ? 130 : 0))
        .bindSheet(this.voiceSheetVisible, this.VoiceProfileSheetBuilder(),
          FqSheetOptions((): void => {
            this.closeVoiceProfileSheet();
          }, 640))

        // 导入菜单锚点（对齐标题栏 + 按钮：+ 在批量按钮左侧，右缘偏移一个菜单位 48 + 16）
        Row() {
          Column()
            .id(TTS_IMPORT_TITLE_ANCHOR_ID)
            .width(24)
            .height(24)
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ right: 64 })
        .margin({ top: appState.topRect + 16 })

        // 批量模式底部操作栏（书架页批量底栏样式）
        if (this.batchMode) {
          Stack() {
            CommonBlur()

            Column({ space: 10 }) {
              Row() {
                Text(`已选 ${this.selectedEngineIds.length} 项`)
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
                Button(this.allEnginesSelected() ? '取消全选' : '全选')
                  .layoutWeight(1)
                  .height(36)
                  .fontSize(13)
                  .padding({ left: 4, right: 4 })
                  .fontWeight(FontWeight.Medium)
                  .borderRadius(10)
                  .backgroundColor($r('sys.color.comp_background_tertiary'))
                  .fontColor($r('sys.color.font_primary'))
                  .onClick((): void => {
                    this.toggleSelectAllEngines();
                  })
                Button('启用')
                  .layoutWeight(1)
                  .height(36)
                  .fontSize(13)
                  .padding({ left: 4, right: 4 })
                  .fontWeight(FontWeight.Medium)
                  .borderRadius(10)
                  .backgroundColor($r('sys.color.comp_background_tertiary'))
                  .fontColor($r('sys.color.font_primary'))
                  .onClick((): void => {
                    this.batchSetSelectedEnabled(true);
                  })
                Button('停用')
                  .layoutWeight(1)
                  .height(36)
                  .fontSize(13)
                  .padding({ left: 4, right: 4 })
                  .fontWeight(FontWeight.Medium)
                  .borderRadius(10)
                  .backgroundColor($r('sys.color.comp_background_tertiary'))
                  .fontColor($r('sys.color.font_primary'))
                  .onClick((): void => {
                    this.batchSetSelectedEnabled(false);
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
          .transition(TransitionEffect.move(TransitionEdge.BOTTOM).animation({ duration: 300, curve: Curve.EaseOut }))
        }
      }
    }
  }

  private refresh(): void {
    this.engines = FqTtsEngineStore.all().slice();
    this.selectedEngineId = this.normalizeEngineId(FqAppSettingsStore.getTtsEngineId());
    // 列表变化后清掉已不存在的勾选（批量模式删除/导入后保持勾选有效）
    if (this.batchMode) {
      const alive: string[] = [];
      for (const id of this.selectedEngineIds) {
        if (this.engines.some((engine: FqHttpTtsEngine): boolean => engine.id === id)) {
          alive.push(id);
        }
      }
      this.selectedEngineIds = alive;
    }
  }

  /** 引擎卡片：httpTTS 引擎行列表 + 空态提示。 */
  @Builder
  private EngineCard() {
    Column() {
      ForEach(this.engines, (engine: FqHttpTtsEngine, index: number) => {
        if (index > 0) {
          this.RowDivider()
        }
        this.EngineRow(engine)
      }, (engine: FqHttpTtsEngine) =>
        `engine_${engine.id}_${engine.enabled}_${engine.tokenValue.length > 0 ? 1 : 0}`
        + `_${engine.styleValue}_${engine.voiceGender}_${engine.voiceAge}_${engine.voiceTags.join(',')}`)
      if (this.engines.length === 0) {
        Column({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.waveform'))
            .fontSize(24)
            .fontColor([$r('sys.color.icon_tertiary')])
          Text('暂无在线引擎')
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
          Text('点右上角 + 按钮导入配置')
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

  /** 单个引擎行：头像 + 名称/描述 + 试听按钮 / 选中勾。 */
  @Builder
  private EngineRow(engine: FqHttpTtsEngine) {
    Row({ space: 12 }) {
      Text(engine.name.length > 0 ? engine.name.substring(0, 1) : '音')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(appState.accentColor)
        .width(34)
        .height(34)
        .borderRadius(17)
        .textAlign(TextAlign.Center)
        .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.12))

      Column({ space: 3 }) {
        Row({ space: 6 }) {
          Text(engine.name)
            .fontSize(14.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(engine.enabled
              ? $r('sys.color.font_primary') : $r('sys.color.font_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (engine.voiceGender.length > 0) {
            Text(this.genderName(engine.voiceGender))
              .fontSize(10)
              .fontWeight(FontWeight.Medium)
              .fontColor(engine.enabled ? appState.accentColor : $r('sys.color.font_tertiary'))
              .padding({ left: 5, right: 5, top: 1.5, bottom: 1.5 })
              .borderRadius(4)
              .backgroundColor(engine.enabled
                ? FqColorUtils.withOpacity(appState.accentColor, 0.12)
                : $r('sys.color.comp_background_tertiary'))
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        Text(this.engineSubtitle(engine))
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.batchMode) {
        // 批量模式：勾选圈（书架页多选徽标样式）；仅进出批量模式带缩放淡入淡出，勾选切换即时
        Stack() {
          SymbolGlyph($r('sys.symbol.circle'))
            .fontSize(21)
            .fontColor([$r('sys.color.icon_tertiary')])
          if (this.isEngineSelected(engine.id)) {
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
              .fontSize(21)
              .fontColor([appState.accentColor])
          }
        }
        .transition(TransitionEffect.OPACITY
          .combine(TransitionEffect.scale({ x: 0.6, y: 0.6 }))
          .animation({ duration: 180, curve: Curve.EaseOut }))
      } else if (this.previewingId === engine.id) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color(appState.accentColor)
      } else if (this.selectedEngineId === engine.id) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(15)
          .fontColor([appState.accentColor])
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .alignItems(VerticalAlign.Center)
    .id(`engine_row_${engine.id}`)
    .onClick((): void => {
      if (this.batchMode) {
        this.toggleEngineSelected(engine);
      } else {
        this.onEngineTap(engine);
      }
    })
    .gesture(
      LongPressGesture({ repeat: false, duration: 400 })
        .onAction((): void => {
          if (!this.batchMode) {
            this.openEngineMenu(engine);
          }
        })
    )
  }

  /** 系统朗读卡片：始终可用的系统引擎行。 */
  @Builder
  private SystemCard() {
    Row({ space: 12 }) {
      Text('系')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(appState.accentColor)
        .width(34)
        .height(34)
        .borderRadius(17)
        .textAlign(TextAlign.Center)
        .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.12))

      Column({ space: 3 }) {
        Text('系统朗读（小艺语音）')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('聆小珊 / 凌飞哲，离线可用')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.selectedEngineId === FQ_TTS_SYSTEM_ENGINE_ID) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(15)
          .fontColor([appState.accentColor])
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .alignItems(VerticalAlign.Center)
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({
      width: 0.6,
      color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent,
    })
    .onClick((): void => {
      fqAudioSession.selectTtsEngine(FQ_TTS_SYSTEM_ENGINE_ID);
      this.selectedEngineId = FQ_TTS_SYSTEM_ENGINE_ID;
    })
  }

  /** 分角色朗读入口卡片：显示当前方案，点按进入方案管理页。 */
  @Builder
  private VoiceCastCard() {
    Row({ space: 12 }) {
      Text('分')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(appState.accentColor)
        .width(34)
        .height(34)
        .borderRadius(17)
        .textAlign(TextAlign.Center)
        .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.12))

      Column({ space: 3 }) {
        Text('分角色朗读')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.activeCastLabel)
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.icon_tertiary')])
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .alignItems(VerticalAlign.Center)
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({
      width: 0.6,
      color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent,
    })
    .onClick((): void => {
      NavPathUtils.push(ROUTE_VOICE_CASTS);
    })
  }

  /** 分角色朗读入口副标题（当前方案名 / 未开启）。 */
  private computeCastLabel(): string {
    const castId: string = FqAppSettingsStore.getTtsCastId();
    if (castId.length > 0) {
      const cast: FqVoiceCast | null = FqVoiceCastStore.byId(castId);
      if (cast !== null) {
        return `当前方案：${cast.name}`;
      }
    }
    return '按说话人切换朗读音色 · 未开启';
  }

  /** 说明卡片。 */
  @Builder
  private NoteCard() {
    Column({ space: 8 }) {
      this.NoteText('httpTTS 引擎需联网使用：将正文分段发送到引擎地址，返回 mp3/wav 音频在线朗读。引擎 JSON 兼容 legado httpTTS 格式（name、url 必填），支持 method、body、contentType、headers、format（mp3/wav）、maxChars 扩展字段，可粘贴、本地文件或网络导入。')
      this.NoteText('内置 Edge 朗读：后端直连微软 Edge 语音，含晓晓等六个中文音色与 Ava/Emma/Brian/Andrew 四个多语言音色（中英混读），无需自建服务，联网可用；删除后可在导入菜单「恢复内置 Edge 引擎」找回。')
      this.NoteText('朗读文本占位符：{{speakText}} 为正文文本（URL 中自动转义），{{speedRate}} 为语速（如 1.25），{{speedPercent}} 为语速百分比（如 125）。')
      this.NoteText('长按引擎可试听、启停或删除，并可设置音色参数（性别、年龄段、沉稳/甜美等特点标签）；声明了密钥（token）或语气（styles）的引擎，长按还可填写密钥、切换语气（如 Azure 晓晓语气插件）。停用或删除使用中的引擎会自动回退系统朗读。引擎选择为全局设置，听书页文字朗读与此处同步生效。')
      this.NoteText('分角色朗读：为旁白与各角色绑定不同朗读引擎，对白与旁白自动切换音色；已启用且设置了音色属性的引擎会自动参与自动分配音色与未指定角色随机音色，按性别→年龄段→特点标签逐级匹配。支持接入 AI 说话人识别（OpenAI 兼容接口）提升识别准确度，未配置时按角色名规则离线识别。')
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
      .margin({ left: FQ_ENGINES_ROW_DIVIDER_INSET, right: 12 })
  }

  /** 全局选中引擎 id 归一（未知/已删除引擎回退系统朗读）。 */
  private normalizeEngineId(engineId: string): string {
    if (engineId !== FQ_TTS_SYSTEM_ENGINE_ID && FqTtsEngineStore.byId(engineId) === null) {
      return FQ_TTS_SYSTEM_ENGINE_ID;
    }
    return engineId;
  }

  /** 引擎行副标题（试听中 / 已停用 / 格式与切分信息 + 音色参数摘要）。 */
  private engineSubtitle(engine: FqHttpTtsEngine): string {
    if (this.previewingId === engine.id) {
      return '正在试听…';
    }
    const profileText: string = fqTtsVoiceProfileSummary(engine.voiceGender, engine.voiceAge,
      engine.voiceTags);
    const profileSuffix: string = profileText.length > 0 ? ` · ${profileText}` : '';
    if (fqTtsIsBuiltinEdgeId(engine.id)) {
      const edgeBase: string = `Edge 直连 · ${engine.maxChars} 字/段${profileSuffix}`;
      return engine.enabled ? edgeBase : `${edgeBase}（已停用）`;
    }
    const method: string = engine.method === 'POST' ? 'POST' : 'GET';
    let base: string = `${method} · ${engine.maxChars} 字/段 · ${engine.format === 'auto' ? '自动识别' : engine.format.toUpperCase()}${profileSuffix}`;
    if (engine.styles.length > 0) {
      const current: FqTtsStyleOption | undefined =
        engine.styles.find((style: FqTtsStyleOption): boolean => style.value === engine.styleValue);
      if (current !== undefined) {
        base = `${base} · ${current.label}`;
      }
    }
    if (engine.tokenHeader.length > 0 && engine.tokenValue.trim().length === 0) {
      base = `未填密钥 · ${base}`;
    }
    return engine.enabled ? base : `${base}（已停用）`;
  }

  /** 引擎行点击：选中（停用引擎提示先启用）。 */
  private onEngineTap(engine: FqHttpTtsEngine): void {
    if (this.previewingId === engine.id) {
      this.previewPlayer.stop();
      this.previewingId = '';
      return;
    }
    if (!engine.enabled) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '引擎已停用，长按重新启用后再选择', duration: 1500 });
      return;
    }
    fqAudioSession.selectTtsEngine(engine.id);
    this.selectedEngineId = engine.id;
  }

  /** 长按引擎：试听 / 填写密钥（声明 token 时）/ 语气（声明 styles 时）/ 启停 / 删除菜单。 */
  private openEngineMenu(engine: FqHttpTtsEngine): void {
    const items: FqMenuItem[] = [];
    const previewItem: FqMenuItem = new FqMenuItem();
    previewItem.label = '试听';
    previewItem.icon = $r('sys.symbol.play_fill');
    previewItem.onAction = (): void => {
      this.previewEngine(engine);
    };
    items.push(previewItem);
    if (engine.tokenHeader.length > 0) {
      const tokenItem: FqMenuItem = new FqMenuItem();
      tokenItem.label = engine.tokenValue.length > 0 ? '更换密钥' : '填写密钥';
      tokenItem.icon = $r('sys.symbol.lock');
      tokenItem.onAction = (): void => {
        this.openTokenDialog(engine);
      };
      items.push(tokenItem);
    }
    if (engine.styles.length > 0) {
      const styleItem: FqMenuItem = new FqMenuItem();
      styleItem.label = '语气';
      styleItem.icon = $r('sys.symbol.waveform');
      for (const style of engine.styles) {
        const styleSub: FqMenuItem = new FqMenuItem();
        styleSub.label = style.label;
        styleSub.selected = style.value === engine.styleValue;
        if (styleSub.selected) {
          styleSub.endIcon = $r('sys.symbol.checkmark');
        }
        styleSub.onAction = (): void => {
          this.applyStyleValue(engine, style.value, style.label);
        };
        styleItem.subItems.push(styleSub);
      }
      items.push(styleItem);
    }
    const profileItem: FqMenuItem = new FqMenuItem();
    profileItem.label = '音色参数';
    profileItem.icon = $r('sys.symbol.waveform');
    profileItem.onAction = (): void => {
      this.openVoiceProfileSheet(engine);
    };
    items.push(profileItem);
    items.push(this.buildGenderMenuItem(engine));
    const toggleItem: FqMenuItem = new FqMenuItem();
    toggleItem.label = engine.enabled ? '停用' : '启用';
    toggleItem.icon = engine.enabled
      ? $r('sys.symbol.pause') : $r('sys.symbol.play');
    toggleItem.onAction = (): void => {
      this.toggleEngine(engine);
    };
    items.push(toggleItem);
    const deleteItem: FqMenuItem = new FqMenuItem();
    deleteItem.label = '删除';
    deleteItem.icon = $r('sys.symbol.trash');
    deleteItem.onAction = (): void => {
      this.confirmDeleteEngine(engine);
    };
    items.push(deleteItem);
    FqMenu.open(this.getUIContext(), `engine_row_${engine.id}`, items);
  }

  /** 试听引擎：合成固定短句 → 临时渲染器播放。 */
  private previewEngine(engine: FqHttpTtsEngine): void {
    if (this.previewingId === engine.id) {
      this.previewPlayer.stop();
      this.previewingId = '';
      return;
    }
    if (this.previewingId.length > 0) {
      this.previewPlayer.stop();
      this.previewingId = '';
    }
    this.previewingId = engine.id;
    const task: FqHttpTtsTask = new FqHttpTtsTask();
    FqHttpTts.synthesize(engine, FqHttpTts.previewText(), FqAppSettingsStore.getTtsRate(), task)
      .then((audioData: FqHttpTtsAudio): Promise<void> => {
        if (this.previewingId !== engine.id) {
          return Promise.resolve();
        }
        return this.previewPlayer.play(audioData);
      })
      .then((): void => {
        if (this.previewingId === engine.id) {
          this.previewingId = '';
        }
      })
      .catch((error: BusinessError): void => {
        if (this.previewingId === engine.id) {
          this.previewingId = '';
        }
        this.getUIContext().getPromptAction().showToast({
          message: error.message.length > 0 ? error.message : '试听失败，请稍后重试',
          duration: 2000,
        });
      });
  }

  /** 启停引擎：停用使用中的引擎自动回退系统朗读。 */
  private toggleEngine(engine: FqHttpTtsEngine): void {
    const enabled: boolean = !engine.enabled;
    FqTtsEngineStore.setEnabled(engine.id, enabled);
    if (!enabled && FqAppSettingsStore.getTtsEngineId() === engine.id) {
      fqAudioSession.selectTtsEngine(FQ_TTS_SYSTEM_ENGINE_ID);
    }
    this.getUIContext().getPromptAction().showToast({
      message: enabled ? '已启用' : '已停用',
      duration: 1000,
    });
  }

  /** 删除引擎确认：删除使用中的引擎自动回退系统朗读。 */
  private confirmDeleteEngine(engine: FqHttpTtsEngine): void {
    DialogManager.ShowConfirm('删除引擎', `确定删除「${engine.name}」？删除后不可恢复。`,
      '删除', (): void => {
        if (this.previewingId === engine.id) {
          this.previewPlayer.stop();
          this.previewingId = '';
        }
        FqTtsEngineStore.remove(engine.id);
        if (FqAppSettingsStore.getTtsEngineId() === engine.id) {
          fqAudioSession.selectTtsEngine(FQ_TTS_SYSTEM_ENGINE_ID);
        }
        this.getUIContext().getPromptAction().showToast({ message: '已删除', duration: 1000 });
      });
  }

  /** 打开引擎密钥弹窗（长按菜单「填写密钥」；保存空串 = 清除）。 */
  private openTokenDialog(engine: FqHttpTtsEngine): void {
    DialogManager.InputTtsToken(engine.tokenLabel, engine.tokenValue, (value: string): void => {
      if (FqTtsEngineStore.setTokenValue(engine.id, value)) {
        this.getUIContext().getPromptAction().showToast({
          message: value.length > 0 ? '密钥已保存' : '密钥已清除',
          duration: 1200,
        });
      }
    });
  }

  /** 切换引擎语气（长按菜单「语气」）。 */
  private applyStyleValue(engine: FqHttpTtsEngine, styleValue: string, styleLabel: string): void {
    if (FqTtsEngineStore.setStyleValue(engine.id, styleValue)) {
      this.getUIContext().getPromptAction().showToast({
        message: `已切换语气：${styleLabel}`,
        duration: 1200,
      });
    }
  }

  /** 音色性别显示名（副标题后缀 / toast）。 */
  private genderName(gender: string): string {
    if (gender === 'male') {
      return '男声';
    }
    if (gender === 'female') {
      return '女声';
    }
    return '';
  }

  /** 长按菜单「音色性别」级联菜单：男声 / 女声 / 未设置。 */
  private buildGenderMenuItem(engine: FqHttpTtsEngine): FqMenuItem {
    const item: FqMenuItem = new FqMenuItem();
    item.label = '音色性别';
    item.subItems.push(this.buildGenderOption(engine, 'male', '男声'));
    item.subItems.push(this.buildGenderOption(engine, 'female', '女声'));
    item.subItems.push(this.buildGenderOption(engine, '', '未设置'));
    return item;
  }

  private buildGenderOption(engine: FqHttpTtsEngine, value: string,
    label: string): FqMenuItem {
    const sub: FqMenuItem = new FqMenuItem();
    sub.label = label;
    sub.selected = engine.voiceGender === value;
    if (sub.selected) {
      sub.endIcon = $r('sys.symbol.checkmark');
    }
    sub.onAction = (): void => {
      this.applyVoiceGender(engine, value, label);
    };
    return sub;
  }

  /** 设置引擎音色性别（长按菜单「音色性别」）；分角色朗读自动分配/随机音色按此匹配男女声。 */
  private applyVoiceGender(engine: FqHttpTtsEngine, gender: string, label: string): void {
    if (FqTtsEngineStore.setVoiceGender(engine.id, gender)) {
      fqAudioSession.refreshTtsCast();
      this.getUIContext().getPromptAction().showToast({
        message: gender.length > 0 ? `已设置音色性别：${label}` : '已清除音色性别设置',
        duration: 1200,
      });
    }
  }

  /** 打开音色参数编辑 sheet（性别/年龄段/特点标签）。 */
  private openVoiceProfileSheet(engine: FqHttpTtsEngine): void {
    this.voiceSheetEngineId = engine.id;
    this.editVoiceGender = engine.voiceGender;
    this.editVoiceAge = engine.voiceAge;
    this.editVoiceTags = engine.voiceTags.slice();
    this.tagInput = '';
    this.voiceSheetVisible = true;
  }

  private closeVoiceProfileSheet(): void {
    this.voiceSheetVisible = false;
    this.voiceSheetEngineId = '';
    this.tagInput = '';
  }

  private voiceSheetEngine(): FqHttpTtsEngine | null {
    if (this.voiceSheetEngineId.length === 0) {
      return null;
    }
    return FqTtsEngineStore.byId(this.voiceSheetEngineId);
  }

  /** 切换特点标签选中态（已选移除，未选添加；超上限提示）。 */
  private toggleVoiceTag(tag: string): void {
    if (this.editVoiceTags.indexOf(tag) >= 0) {
      this.editVoiceTags = this.editVoiceTags.filter((item: string): boolean => item !== tag);
      return;
    }
    if (this.editVoiceTags.length >= FQ_TTS_VOICE_TAG_MAX_COUNT) {
      this.getUIContext().getPromptAction()
        .showToast({ message: `最多 ${FQ_TTS_VOICE_TAG_MAX_COUNT} 个标签`, duration: 1200 });
      return;
    }
    this.editVoiceTags = fqTtsVoiceTagsClamp(this.editVoiceTags.concat([tag]));
  }

  /** 自由输入添加特点标签。 */
  private addCustomVoiceTag(): void {
    const raw: string = this.tagInput.trim();
    if (raw.length === 0) {
      return;
    }
    if (this.editVoiceTags.indexOf(raw) >= 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '标签已存在', duration: 1000 });
      return;
    }
    if (this.editVoiceTags.length >= FQ_TTS_VOICE_TAG_MAX_COUNT) {
      this.getUIContext().getPromptAction()
        .showToast({ message: `最多 ${FQ_TTS_VOICE_TAG_MAX_COUNT} 个标签`, duration: 1200 });
      return;
    }
    const clamped: string[] = fqTtsVoiceTagsClamp([raw]);
    if (clamped.length === 0) {
      return;
    }
    this.editVoiceTags = fqTtsVoiceTagsClamp(this.editVoiceTags.concat(clamped));
    this.tagInput = '';
  }

  /** 当前已选但不在常用标签里的自定义标签（用于展示可移除 chip）。 */
  private customVoiceTags(): string[] {
    return this.editVoiceTags.filter((tag: string): boolean => COMMON_VOICE_TAGS.indexOf(tag) < 0);
  }

  /** 保存音色参数到引擎仓库并即时生效。 */
  private saveVoiceProfile(): void {
    const engine: FqHttpTtsEngine | null = this.voiceSheetEngine();
    if (engine === null) {
      this.closeVoiceProfileSheet();
      return;
    }
    if (FqTtsEngineStore.setVoiceProfile(engine.id, this.editVoiceGender, this.editVoiceAge,
      this.editVoiceTags)) {
      fqAudioSession.refreshTtsCast();
      this.getUIContext().getPromptAction()
        .showToast({ message: '音色参数已保存', duration: 1200 });
    }
    this.closeVoiceProfileSheet();
  }

  /** 音色参数编辑半模态。 */
  @Builder
  private VoiceProfileSheetBuilder() {
    CommonSheet({
      sheetTitle: '音色参数',
      showClose: true,
      closeClick: (): void => {
        this.closeVoiceProfileSheet();
      },
    }) {
      this.VoiceProfileSheetContent()
    }
  }

  @Builder
  private VoiceProfileSheetContent() {
    List({ space: 12 }) {
      ListItem() {
        Column({ space: 4 }) {
          Text(this.voiceSheetEngineName())
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text(this.profileEditSummary())
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }

      ListItem() {
        Column({ space: 8 }) {
          Text('性别')
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(VOICE_GENDER_OPTIONS, (option: string) => {
              this.ProfileChip(fqTtsVoiceGenderLabel(option),
                this.editVoiceGender === option, (): void => {
                  this.editVoiceGender = option;
                })
            }, (option: string) =>
              `gender_${option}_${this.editVoiceGender === option ? 1 : 0}`)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }

      ListItem() {
        Column({ space: 8 }) {
          Text('年龄段')
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(VOICE_AGE_OPTIONS, (option: string) => {
              this.ProfileChip(fqTtsVoiceAgeLabel(option),
                this.editVoiceAge === option, (): void => {
                  this.editVoiceAge = option;
                })
            }, (option: string) =>
              `age_${option}_${this.editVoiceAge === option ? 1 : 0}`)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }

      ListItem() {
        Column({ space: 8 }) {
          Text('特点标签')
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(COMMON_VOICE_TAGS, (tag: string) => {
              this.ProfileChip(tag, this.editVoiceTags.indexOf(tag) >= 0, (): void => {
                this.toggleVoiceTag(tag);
              })
            }, (tag: string) =>
              `tag_${tag}_${this.editVoiceTags.indexOf(tag) >= 0 ? 1 : 0}`)
            ForEach(this.customVoiceTags(), (tag: string) => {
              this.ProfileChip(`${tag} ×`, true, (): void => {
                this.toggleVoiceTag(tag);
              })
            }, (tag: string) => `custom_${tag}`)
          }
          Row({ space: 8 }) {
            TextInput({ text: this.tagInput, placeholder: '输入自定义标签（如 沧桑）' })
              .layoutWeight(1)
              .height(38)
              .fontSize(13)
              .maxLength(12)
              .backgroundColor($r('sys.color.comp_background_tertiary'))
              .borderRadius(10)
              .onChange((value: string): void => {
                this.tagInput = value;
              })
            Button('添加')
              .height(38)
              .fontSize(13)
              .borderRadius(10)
              .backgroundColor(appState.accentColor)
              .fontColor(Color.White)
              .onClick((): void => {
                this.addCustomVoiceTag();
              })
          }
          .width('100%')
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }

      ListItem() {
        Button('保存')
          .width('100%')
          .height(42)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .borderRadius(12)
          .backgroundColor(appState.accentColor)
          .fontColor(Color.White)
          .onClick((): void => {
            this.saveVoiceProfile();
          })
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 20, right: 20, top: 4 })
    .contentEndOffset(appState.bottomRect + 20)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }

  /** 音色参数 chip 选项。 */
  @Builder
  private ProfileChip(label: string, selected: boolean, onTap: () => void) {
    Text(label)
      .fontSize(13)
      .fontColor(selected ? appState.accentColor : $r('sys.color.font_primary'))
      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
      .margin({ right: 8, bottom: 8 })
      .borderRadius(14)
      .backgroundColor(selected
        ? FqColorUtils.withOpacity(appState.accentColor, 0.14)
        : $r('sys.color.comp_background_tertiary'))
      .onClick((): void => {
        onTap();
      })
  }

  /** 编辑中的引擎名（已删除回退提示）。 */
  private voiceSheetEngineName(): string {
    const engine: FqHttpTtsEngine | null = this.voiceSheetEngine();
    return engine !== null ? engine.name : '引擎已删除';
  }

  /** 编辑态参数摘要（sheet 顶部实时预览）。 */
  private profileEditSummary(): string {
    const summary: string = fqTtsVoiceProfileSummary(this.editVoiceGender, this.editVoiceAge,
      this.editVoiceTags);
    return summary.length > 0 ? `当前音色：${summary}` : '当前音色未标注属性';
  }

  /** 进入/退出批量模式（右上角按钮切换，退出清空勾选）。 */
  private toggleBatchMode(): void {
    if (this.batchMode) {
      this.exitBatchMode();
      return;
    }
    this.batchMode = true;
    this.selectedEngineIds = [];
  }

  /** 退出批量模式并清空勾选。 */
  private exitBatchMode(): void {
    this.batchMode = false;
    this.selectedEngineIds = [];
  }

  /** 引擎是否已勾选（批量模式）。 */
  private isEngineSelected(id: string): boolean {
    return this.selectedEngineIds.indexOf(id) >= 0;
  }

  /** 勾选/取消勾选引擎（批量模式）。 */
  private toggleEngineSelected(engine: FqHttpTtsEngine): void {
    const index: number = this.selectedEngineIds.indexOf(engine.id);
    if (index >= 0) {
      this.selectedEngineIds.splice(index, 1);
    } else {
      this.selectedEngineIds.push(engine.id);
    }
  }

  /** 是否已全选（批量模式）。 */
  private allEnginesSelected(): boolean {
    return this.engines.length > 0 && this.selectedEngineIds.length === this.engines.length;
  }

  /** 全选/取消全选（批量模式）。 */
  private toggleSelectAllEngines(): void {
    if (this.allEnginesSelected()) {
      this.selectedEngineIds = [];
      return;
    }
    this.selectedEngineIds = this.engines.map((engine: FqHttpTtsEngine): string => engine.id);
  }

  /** 批量启停勾选的引擎（状态不变跳过；停用使用中的引擎自动回退系统朗读；留在批量模式便于继续操作）。 */
  private batchSetSelectedEnabled(enabled: boolean): void {
    if (this.selectedEngineIds.length === 0) {
      this.getUIContext().getPromptAction().showToast({
        message: enabled ? '请先勾选要启用的引擎' : '请先勾选要停用的引擎',
        duration: 1500,
      });
      return;
    }
    const ids: string[] = this.selectedEngineIds.slice();
    const currentId: string = FqAppSettingsStore.getTtsEngineId();
    let changed: number = 0;
    let fallback: boolean = false;
    for (const id of ids) {
      const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(id);
      if (engine === null || engine.enabled === enabled) {
        continue;
      }
      if (!enabled && engine.id === currentId) {
        fallback = true;
      }
      FqTtsEngineStore.setEnabled(id, enabled);
      changed++;
    }
    if (fallback) {
      fqAudioSession.selectTtsEngine(FQ_TTS_SYSTEM_ENGINE_ID);
    }
    if (changed > 0) {
      this.getUIContext().getPromptAction().showToast({
        message: enabled ? `已启用 ${changed} 个引擎` : `已停用 ${changed} 个引擎`,
        duration: 1000,
      });
    }
  }

  /** 批量删除勾选的引擎（确认弹窗；删除使用中的引擎自动回退系统朗读）。 */
  private batchDeleteSelected(): void {
    if (this.selectedEngineIds.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '请先勾选要删除的引擎', duration: 1500 });
      return;
    }
    const ids: string[] = this.selectedEngineIds.slice();
    const count: number = ids.length;
    DialogManager.ShowConfirm('删除引擎', `确定删除选中的 ${count} 个引擎？删除后不可恢复。`,
      '删除', (): void => {
        if (this.previewingId.length > 0 && ids.indexOf(this.previewingId) >= 0) {
          this.previewPlayer.stop();
          this.previewingId = '';
        }
        for (const id of ids) {
          FqTtsEngineStore.remove(id);
        }
        if (ids.indexOf(FqAppSettingsStore.getTtsEngineId()) >= 0) {
          fqAudioSession.selectTtsEngine(FQ_TTS_SYSTEM_ENGINE_ID);
        }
        this.exitBatchMode();
        this.getUIContext().getPromptAction()
          .showToast({ message: `已删除 ${count} 个引擎`, duration: 1000 });
      });
  }

  /** 打开导入弹窗：Textarea 粘贴/输入 httpTTS 引擎 JSON，确认后解析导入。 */
  private openImportDialog(): void {
    DialogManager.InputTtsImport('', (text: string): void => {
      this.importEnginesFromText(text);
    });
  }

  /** 导入菜单（右上角按钮与「添加 / 导入引擎」行共用，锚点跟随触发方）：粘贴、文件、网络、恢复内置。 */
  private openImportMenu(anchorId: string): void {
    const items: FqMenuItem[] = [];
    const pasteItem: FqMenuItem = new FqMenuItem();
    pasteItem.label = '粘贴 / 手动输入';
    pasteItem.icon = $r('sys.symbol.doc_plaintext');
    pasteItem.onAction = (): void => {
      this.openImportDialog();
    };
    items.push(pasteItem);
    const fileItem: FqMenuItem = new FqMenuItem();
    fileItem.label = '导入 JSON 文件';
    fileItem.icon = $r('sys.symbol.externaldrive');
    fileItem.onAction = (): void => {
      this.pickImportFile();
    };
    items.push(fileItem);
    const netItem: FqMenuItem = new FqMenuItem();
    netItem.label = '网络导入（输入网址）';
    netItem.icon = $r('sys.symbol.download');
    netItem.onAction = (): void => {
      this.openNetImportDialog();
    };
    items.push(netItem);
    const builtinItem: FqMenuItem = new FqMenuItem();
    builtinItem.label = '恢复内置 Edge 引擎';
    builtinItem.icon = $r('sys.symbol.arrow_clockwise');
    builtinItem.onAction = (): void => {
      this.restoreBuiltinEngines();
    };
    items.push(builtinItem);
    FqMenu.open(this.getUIContext(), anchorId, items);
  }

  /** 从本地 JSON 文件导入：系统选择器（json/txt）→ 读取 → 解析导入。 */
  private async pickImportFile(): Promise<void> {
    try {
      const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
      const uris: string[] = await docPicker.select({
        maxSelectNumber: 1,
        fileSuffixFilters: ['json', 'txt'],
      });
      if (uris.length === 0) {
        return;
      }
      const text: string = this.readImportFile(uris[0]);
      this.importEnginesFromText(text);
    } catch (error) {
      const err: BusinessError = error as BusinessError;
      this.getUIContext().getPromptAction().showToast({
        message: err.message.length > 0 ? err.message : '读取文件失败，请重试',
        duration: 2000,
      });
    }
  }

  /** 读取导入文件（≤2MB），UTF-8 解码为文本。 */
  private readImportFile(uri: string): string {
    const file: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const stat: fileIo.Stat = fileIo.statSync(file.fd);
      if (stat.size <= 0 || stat.size > 2 * 1024 * 1024) {
        throw new Error('配置文件超过 2 MB 或不可读');
      }
      const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
      fileIo.readSync(file.fd, buffer);
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { fatal: false });
      return decoder.decodeWithStream(new Uint8Array(buffer), { stream: false });
    } finally {
      try {
        fileIo.closeSync(file);
      } catch (closeError) {
        // 关闭失败忽略
      }
    }
  }

  /** 网络导入弹窗：输入配置网址，确认后下载并解析导入。 */
  private openNetImportDialog(): void {
    DialogManager.InputTtsNetImport('', (url: string): void => {
      this.importEnginesFromNet(url);
    });
  }

  /** 下载网络配置并导入（与粘贴导入共用解析与结果提示）。 */
  private async importEnginesFromNet(url: string): Promise<void> {
    if (this.netImporting) {
      return;
    }
    this.netImporting = true;
    this.getUIContext().getPromptAction().showToast({ message: '正在下载配置…', duration: 1000 });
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
        throw new Error('配置内容为空');
      }
      if (text.length > 2 * 1024 * 1024) {
        throw new Error('配置内容超过 2 MB');
      }
      this.importEnginesFromText(text);
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({
        message: error instanceof Error && error.message.length > 0
          ? error.message : '网络导入失败，请检查网址',
        duration: 2000,
      });
    } finally {
      FqHttpTts.safeDestroy(client);
      this.netImporting = false;
    }
  }

  /** 恢复内置 Edge 引擎：补回缺失音色（已有的保留不动）。 */
  private restoreBuiltinEngines(): void {
    const added: number = FqTtsEngineStore.restoreBuiltinEdgeEngines();
    this.getUIContext().getPromptAction().showToast({
      message: added > 0 ? `已恢复 ${added} 个内置 Edge 引擎` : '内置 Edge 引擎已全部在列',
      duration: 1500,
    });
  }

  /** 解析并导入引擎配置文本（弹窗确认后调用）。 */
  private importEnginesFromText(text: string): void {
    let engines: FqHttpTtsEngine[] = [];
    try {
      engines = FqHttpTts.parseEnginesJson(text);
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({
        message: error instanceof Error ? error.message : '导入内容不是有效的 httpTTS JSON',
        duration: 2500,
      });
      return;
    }
    let added: number = 0;
    for (const engine of engines) {
      if (FqTtsEngineStore.put(engine)) {
        added++;
      }
    }
    this.getUIContext().getPromptAction().showToast({
      message: added > 0 ? `已导入 ${added} 个引擎` : '引擎数量已达上限',
      duration: 1800,
    });
  }
}
