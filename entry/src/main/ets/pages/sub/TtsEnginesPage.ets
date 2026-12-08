/**
 * TTS 引擎管理页（设置-TTS 引擎入口）：
 * - 引擎列表：httpTTS 在线朗读引擎（legado JSON 导入）+ 内置 Edge 引擎，
 *   点选全局生效，长按弹菜单试听/启停/删除；
 * - 系统朗读：系统朗读引擎（小艺语音），始终可用；
 * - 导入：右上角按钮或「添加 / 导入引擎」行打开菜单——粘贴/手动输入、
 *   导入本地 JSON 文件、网络导入（输入网址）、恢复内置 Edge 引擎。
 */

import audio from '@ohos.multimedia.audio';
import http from '@ohos.net.http';
import { BusinessError } from '@kit.BasicServicesKit';
import { picker, fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { CommonNav } from '../../view/CommonNav';
import { FqTitleBarMenuOptions } from '../../model/FqNavModels';
import { FqAppSettingsStore } from '../../core/FqAppSettingsStore';
import { fqAudioSession, FqAudioSession } from '../../core/FqAudioSession';
import { FqHttpTts, FqHttpTtsAudio, FqHttpTtsEngine, FqHttpTtsTask,
  FQ_TTS_SYSTEM_ENGINE_ID, fqTtsIsBuiltinEdgeId } from '../../core/FqHttpTts';
import { FqTtsEngineStore } from '../../core/FqTtsEngineStore';
import { fqStoreBus, FqStoreBus } from '../../core/FqStoreBus';
import { DialogManager } from '../../utils/DialogUtils';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { appState } from '../../entryability/AppState';
import { FqColorUtils } from '../../utils/FqColorUtils';

/** 标题栏下方内容起始偏移。 */
const FQ_ENGINES_TOP_INSET: number = 56;
/** 行内分割线左侧避让：行 padding 14 + 头像 34 + 间距 12。 */
const FQ_ENGINES_ROW_DIVIDER_INSET: number = 60;

/** 一次性试听播放器：合成 PCM → 临时 AudioRenderer 播完即释放（不经 fqAudioSession）。 */
class FqTtsPreviewPlayer {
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
  private previewPlayer: FqTtsPreviewPlayer = new FqTtsPreviewPlayer();

  aboutToAppear(): void {
    this.selectedEngineId = this.normalizeEngineId(FqAppSettingsStore.getTtsEngineId());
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

  build() {
    CommonNav({
      titleBarOp: FqTitleBarMenuOptions('TTS 引擎', $r('sys.symbol.doc_plaintext'),
        'import', (): void => {
          this.openImportMenu();
        }),
      scroller: this.scroller,
    }) {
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
          this.SectionHeader('说明')
        }
        ListItem() {
          this.NoteCard()
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 40 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .contentStartOffset(appState.topRect + FQ_ENGINES_TOP_INSET)
      .contentEndOffset(appState.bottomRect + 24)
    }
  }

  private refresh(): void {
    this.engines = FqTtsEngineStore.all().slice();
    this.selectedEngineId = this.normalizeEngineId(FqAppSettingsStore.getTtsEngineId());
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
      }, (engine: FqHttpTtsEngine) => `engine_${engine.id}_${engine.enabled}`)
      if (this.engines.length === 0) {
        Column({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.waveform'))
            .fontSize(24)
            .fontColor([$r('sys.color.icon_tertiary')])
          Text('暂无在线引擎')
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
          Text('点右上角按钮或下方「添加 / 导入引擎」导入配置')
            .fontSize(11.5)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .width('100%')
        .padding({ top: 22, bottom: 22 })
        .alignItems(HorizontalAlign.Center)
      }
      if (this.engines.length > 0) {
        this.RowDivider()
      }
      this.ImportRow()
    }
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({
      width: 0.6,
      color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent,
    })
    .width('100%')
  }

  /** 导入引擎入口行（导入菜单锚点，右上角按钮共用同一菜单）。 */
  @Builder
  private ImportRow() {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.plus'))
        .fontSize(15)
        .fontColor([appState.accentColor])
      Text('添加 / 导入引擎')
        .fontSize(13.5)
        .fontWeight(FontWeight.Medium)
        .fontColor(appState.accentColor)
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .alignItems(VerticalAlign.Center)
    .id('tts_import_anchor')
    .onClick((): void => {
      this.openImportMenu();
    })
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
        Text(engine.name)
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(engine.enabled
            ? $r('sys.color.font_primary') : $r('sys.color.font_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.engineSubtitle(engine))
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.previewingId === engine.id) {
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
      this.onEngineTap(engine);
    })
    .gesture(
      LongPressGesture({ repeat: false, duration: 400 })
        .onAction((): void => {
          this.openEngineMenu(engine);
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

  /** 说明卡片。 */
  @Builder
  private NoteCard() {
    Column({ space: 8 }) {
      this.NoteText('httpTTS 引擎需联网使用：将正文分段发送到引擎地址，返回 mp3/wav 音频在线朗读。引擎 JSON 兼容 legado httpTTS 格式（name、url 必填），支持 method、body、contentType、headers、format（mp3/wav）、maxChars 扩展字段，可粘贴、本地文件或网络导入。')
      this.NoteText('内置 Edge 朗读：后端直连微软 Edge 语音（晓晓/晓伊/云健/云希/云夏/云扬），无需自建服务，联网可用；删除后可在导入菜单「恢复内置 Edge 引擎」找回。')
      this.NoteText('朗读文本占位符：{{speakText}} 为正文文本（URL 中自动转义），{{speedRate}} 为语速（如 1.25），{{speedPercent}} 为语速百分比（如 125）。')
      this.NoteText('长按引擎可试听、启停或删除；停用或删除使用中的引擎会自动回退系统朗读。引擎选择为全局设置，听书页文字朗读与此处同步生效。')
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

  /** 引擎行副标题（试听中 / 已停用 / 格式与切分信息）。 */
  private engineSubtitle(engine: FqHttpTtsEngine): string {
    if (this.previewingId === engine.id) {
      return '正在试听…';
    }
    if (fqTtsIsBuiltinEdgeId(engine.id)) {
      const edgeBase: string = `Edge 直连 · ${engine.maxChars} 字/段`;
      return engine.enabled ? edgeBase : `${edgeBase}（已停用）`;
    }
    const method: string = engine.method === 'POST' ? 'POST' : 'GET';
    const base: string = `${method} · ${engine.maxChars} 字/段 · ${engine.format === 'auto' ? '自动识别' : engine.format.toUpperCase()}`;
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

  /** 长按引擎：试听 / 启停 / 删除菜单。 */
  private openEngineMenu(engine: FqHttpTtsEngine): void {
    const items: FqMenuItem[] = [];
    const previewItem: FqMenuItem = new FqMenuItem();
    previewItem.label = '试听';
    previewItem.icon = $r('sys.symbol.play_fill');
    previewItem.onAction = (): void => {
      this.previewEngine(engine);
    };
    items.push(previewItem);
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

  /** 打开导入弹窗：Textarea 粘贴/输入 httpTTS 引擎 JSON，确认后解析导入。 */
  private openImportDialog(): void {
    DialogManager.InputTtsImport('', (text: string): void => {
      this.importEnginesFromText(text);
    });
  }

  /** 导入菜单（右上角按钮与「添加 / 导入引擎」行共用）：粘贴、文件、网络、恢复内置。 */
  private openImportMenu(): void {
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
    FqMenu.open(this.getUIContext(), 'tts_import_anchor', items);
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
