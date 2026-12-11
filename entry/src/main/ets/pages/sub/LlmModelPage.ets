/**
 * 端侧识别模型页（分角色朗读 → AI 说话人识别 → 端侧识别）：
 * - 精选模型下载（Qwen3-4B-Instruct-2507-MNN，ModelScope 直链，断点续传可取消）；
 * - 模型删除（清公共 Download/<包名>/models/ 下对应目录）；
 * - 真机性能测试：加载耗时 + 真实批处理识别 prompt（ch1 首批，10 引号 +
 *   跨度窗口）的 prefill / decode 速度，为端侧识别档 go/no-go 提供数据。
 */

import { CommonNav } from '../../view/CommonNav';
import { FqTitleBarOptions } from '../../model/FqNavModels';
import { appState } from '../../entryability/AppState';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FqLlmModel, FQ_LLM_MODEL_QWEN3_4B, FqLlmDownloadProgress } from '../../core/FqLlmModel';
import { createSession, submit, reset, destroySession, FqLlmResult } from 'libfqllm_napi.so';

const TAG: string = 'LlmModelPage';
/** 标题栏下方内容起始偏移。 */
const FQ_LLM_PAGE_TOP_INSET: number = 56;
/** 基准 prompt：ch1 首批真实批处理识别查询（窗口 + 10 引号 + 输出指令，x64 选型评测同款）。 */
const FQ_BENCH_PROMPT: string = '根据小说上下文判断对白列表中每条引号内容的说话人。已知主要角色：林安（男主）、唐婉（林安未婚妻）、安景天（林安战友）；其他人物按身份命名（唐婉的母亲叫唐母、唐婉的弟弟叫唐天、信贷公司的人叫信贷员或张总、实验室留守的年轻人叫实习生）。规则：拟声音效（如"砰砰砰！""啪嗒。"）、短信提示音、屏幕/工牌/日期文字、电梯语音、原文引用的词语，说话人是"旁白"；短信内容按发短信的人；结合动作描写、称呼、对话轮替判断。输出要求：只输出一个JSON数组，不要输出任何其他文字，格式[{"id":1,"speaker":"名字或旁白"},...]，id与对白列表编号一致。小说片段：身后是成群嘶吼的丧尸，面目狰狞。 不敢停歇。 一旦停下，这群复生的死者会将他撕成碎片，啃食他的血肉。 2035年，12月。 三年前的末日爆发，将整个世界拖入了地狱。 眼见离搭建的安全屋越来越近，他原本绝望的脸上像是看见了希望。 “砰砰砰！” “开门！快开门！” 林安疯狂地拍打着厚重的铁门，身后丧尸离他不足百米。 腐烂的恶臭扑鼻。 “药我拿回来了！快开门啊！唐婉！” 安全屋内是他未婚妻的一家三口。 “唰。” 窗户拉开，铁门未开。 一只眼睛透过狭小的铁窗看着他，满是关切。 林安认出来了，那是唐婉。 “唐婉！是我！快开门啊！” 林安撕心裂肺，胸口的伤口被牵动扩大。 溢出的鲜血引得身后丧尸愈发狂躁，速度陡然加快。 听到声音后。 铁窗里的那只眼转而看向他手上的药。 那是林安拼死找到，给唐婉弟弟退烧的药。 “林安，我这就给你开门。” 门内声音急切，平复了林安慌乱的心。 进去后就安全了。 危机四伏的城市边缘，这间亲手搭建的安全屋是他唯一的家。 “你先把药递进来，我把铁栓放下。” 林安闻言浑身虚脱，急忙将手中的药盒费力地塞进铁窗。 只是心中隐隐不安。 为什么...不直接开门？ 铁窗里的手飞快地一把抽走药盒，却没有开门。 “唐婉？！” 林安难以置信的声音在黑夜中刺耳绝望。 他心底一沉，浑身冰冷。 为什么...还不开门？！ 他已经能听见身后的丧尸近在耳边。 “林安，我看见你胸口的伤了。” 唐婉的声音顿了顿，不复原来的关切，极为平静。 像是和陌生人一般说话。 “你有可能被感染了。” “我不会让你进来的。” 林安如坠冰窟，身后的丧尸已经扑到了他的身上。 对白列表：1. “砰砰砰！” 2. “开门！快开门！” 3. “药我拿回来了！快开门啊！唐婉！” 4. “唰。” 5. “唐婉！是我！快开门啊！” 6. “林安，我这就给你开门。” 7. “你先把药递进来，我把铁栓放下。” 8. “唐婉？！” 9. “林安，我看见你胸口的伤了。” 10. “你有可能被感染了。”';
/** 测试输出 token 上限：10 条 JSON 数组实测 ~300 token，512 留裕量。 */
const FQ_BENCH_MAX_NEW_TOKENS: number = 512;

/** 格式化字节数（GB/MB 自适应，一位小数）。 */
function fqFormatBytes(bytes: number): string {
  if (bytes >= 1024 * 1024 * 1024) {
    return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)}GB`;
  }
  return `${(bytes / (1024 * 1024)).toFixed(1)}MB`;
}

/** 单次 submit 结果转报告行。 */
function fqBenchLines(label: string, result: FqLlmResult, wallMs: number): string[] {
  const lines: string[] = [];
  const prefillS: number = result.prefillUs / 1000000;
  const decodeS: number = result.decodeUs / 1000000;
  lines.push(`${label}：总耗时 ${(wallMs / 1000).toFixed(1)}s`
    + `（加载 ${(result.loadUs / 1000000).toFixed(1)}s）`);
  lines.push(`  prefill ${result.promptLen} tokens / ${(prefillS).toFixed(1)}s = `
    + `${prefillS > 0 ? (result.promptLen / prefillS).toFixed(1) : '-'} tok/s`);
  lines.push(`  decode ${result.genLen} tokens / ${(decodeS).toFixed(1)}s = `
    + `${decodeS > 0 ? (result.genLen / decodeS).toFixed(1) : '-'} tok/s`);
  lines.push(`  首字延迟 ${(result.ttfaUs / 1000).toFixed(0)}ms，status=${result.status}`);
  return lines;
}

@ComponentV2
export struct LlmModelPage {
  private scroller: Scroller = new Scroller();
  @Local installed: boolean = false;
  @Local checking: boolean = true;
  @Local downloading: boolean = false;
  @Local progressBytes: number = 0;
  @Local progressTotal: number = FQ_LLM_MODEL_QWEN3_4B.totalBytes;
  @Local testing: boolean = false;
  @Local testLines: string[] = [];

  aboutToAppear(): void {
    this.refreshInstalled();
  }

  /** 刷新模型安装状态。 */
  private refreshInstalled(): void {
    this.checking = true;
    FqLlmModel.isInstalled(getContext(this), FQ_LLM_MODEL_QWEN3_4B).then((ok: boolean): void => {
      this.installed = ok;
      this.checking = false;
    });
  }

  /** 开始/继续下载（断点续传）。 */
  private startDownload(): void {
    if (this.downloading || this.testing) {
      return;
    }
    this.downloading = true;
    this.progressBytes = 0;
    this.progressTotal = FQ_LLM_MODEL_QWEN3_4B.totalBytes;
    FqLlmModel.download(getContext(this), FQ_LLM_MODEL_QWEN3_4B,
      (progress: FqLlmDownloadProgress): void => {
        this.progressBytes = progress.bytesDone;
        this.progressTotal = progress.totalBytes;
      }).then((ok: boolean): void => {
        this.downloading = false;
        if (ok) {
          this.installed = true;
        }
      });
  }

  /** 取消下载（保留断点）。 */
  private cancelDownload(): void {
    FqLlmModel.cancelDownload();
  }

  /** 确认删除模型。 */
  private confirmDelete(): void {
    FqLlmModel.uninstall(getContext(this), FQ_LLM_MODEL_QWEN3_4B).then((ok: boolean): void => {
      if (ok) {
        this.installed = false;
        this.testLines = [];
      }
    });
  }

  /** 真机性能测试：真实批处理 prompt 冷/热各一次。 */
  private runBenchmark(): void {
    if (this.testing || this.downloading || !this.installed) {
      return;
    }
    this.testing = true;
    this.runBenchmarkInternal();
  }

  private async runBenchmarkInternal(): Promise<void> {
    const lines: string[] = [];
    let sessionId: number = -1;
    try {
      const dir: string = await FqLlmModel.modelDir(getContext(this), FQ_LLM_MODEL_QWEN3_4B);
      const t0: number = Date.now();
      sessionId = createSession(dir);
      const first: FqLlmResult = await submit(sessionId, FQ_BENCH_PROMPT, FQ_BENCH_MAX_NEW_TOKENS);
      const wall1: number = Date.now() - t0;
      lines.push(...fqBenchLines('第 1 次（含模型加载）', first, wall1));
      reset(sessionId);
      const t1: number = Date.now();
      const second: FqLlmResult = await submit(sessionId, FQ_BENCH_PROMPT, FQ_BENCH_MAX_NEW_TOKENS);
      const wall2: number = Date.now() - t1;
      lines.push(...fqBenchLines('第 2 次（热）', second, wall2));
      lines.push(`输出节选：${second.text.substring(0, 80)}`);
    } catch (error) {
      hilog.error(0x0001, TAG, `benchmark failed: ${error}`);
      lines.push(`测试失败：${error}`);
    } finally {
      if (sessionId >= 0) {
        destroySession(sessionId);
      }
      this.testLines = lines;
      this.testing = false;
    }
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarOptions('端侧识别模型', false),
      scroller: this.scroller,
    }) {
      List({ space: 12 }) {
        ListItem() {
          Column({ space: 12 }) {
            this.SectionHeader('模型管理')
            this.ModelCard()
          }
        }
        if (this.testLines.length > 0) {
          ListItem() {
            Column({ space: 12 }) {
              this.SectionHeader('测试结果')
              this.ResultCard()
            }
          }
        }
        ListItem() {
          Column({ space: 12 }) {
            this.SectionHeader('说明')
            this.InfoCard()
          }
        }
      }
      .padding({ left: 16, right: 16, top: 10  })
      .width('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .contentStartOffset(appState.topRect + FQ_LLM_PAGE_TOP_INSET)
      .contentEndOffset(appState.bottomRect + 24)
    }
  }

  /** 小标题（设置页同款：强调色竖条 + 加粗标题）。 */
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

  /** 说明卡。 */
  @Builder
  private InfoCard() {
    Column({ space: 8 }) {
      Text('分角色朗读的说话人识别分三档：规则匹配（离线毫秒级）→ 端侧模型（离线兜底）→ 云端大模型（质量最好）。')
        .fontSize(13.5)
        .fontColor($r('sys.color.font_secondary'))
        .lineHeight(21)
      Text('端侧档在本机运行 Qwen3-4B 识别模型：不联网、不上传正文，仅处理规则无法归属的对白。模型体积较大（约 2.3GB），下载后存放于公共下载目录，卸载重装无需重新下载。')
        .fontSize(13.5)
        .fontColor($r('sys.color.font_secondary'))
        .lineHeight(21)
      Text('建议 8GB 以上内存设备使用；识别速度取决于设备性能，慢于云端属正常现象。')
        .fontSize(13.5)
        .fontColor($r('sys.color.font_secondary'))
        .lineHeight(21)
      Text('注意，使用端侧识别模型，可能会造成发热现象，如不喜欢，可以停用端侧识别')
        .fontSize(13.5)
        .fontColor($r('sys.color.font_secondary'))
        .lineHeight(21)
    }
    .padding(14)
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    .width('100%')
  }

  /** 模型卡：状态 + 操作。 */
  @Builder
  private ModelCard() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.waveform_1'))
          .fontSize(26)
          .fontColor([appState.accentColor])
        Column({ space: 3 }) {
          Text(FQ_LLM_MODEL_QWEN3_4B.title)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text(`${fqFormatBytes(FQ_LLM_MODEL_QWEN3_4B.totalBytes)} · ${FQ_LLM_MODEL_QWEN3_4B.description}`)
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
        }.alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')

      if (this.checking) {
        Text('检查中…')
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
      } else if (this.downloading) {
        Progress({ value: this.progressBytes, total: this.progressTotal, type: ProgressType.Linear })
          .width('100%')
          .color(appState.accentColor)
        Row() {
          Text(`下载中 ${fqFormatBytes(this.progressBytes)} / ${fqFormatBytes(this.progressTotal)}`)
            .fontSize(12.5)
            .fontColor($r('sys.color.font_secondary'))
            .layoutWeight(1)
          Button('取消')
            .fontSize(13)
            .height(30)
            .padding({ left: 14, right: 14 })
            .onClick((): void => {
              this.cancelDownload();
            })
        }
        .width('100%')
      } else if (this.installed) {
        Row({ space: 10 }) {
          Text('已下载')
            .fontSize(13)
            .fontColor('#FF10B981')
            .layoutWeight(1)
          Button(this.testing ? '测试中…' : '性能测试')
            .fontSize(13)
            .height(30)
            .padding({ left: 14, right: 14 })
            .enabled(!this.testing)
            .onClick((): void => {
              this.runBenchmark();
            })
          Button('删除')
            .fontSize(13)
            .height(30)
            .padding({ left: 14, right: 14 })
            .onClick((): void => {
              this.confirmDelete();
            })
        }
        .width('100%')
      } else {
        Button(`下载模型（${fqFormatBytes(FQ_LLM_MODEL_QWEN3_4B.totalBytes)}）`)
          .fontSize(14)
          .height(36)
          .width('100%')
          .onClick((): void => {
            this.startDownload();
          })
      }
    }
    .padding(14)
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    .width('100%')
  }

  /** 测试结果卡。 */
  @Builder
  private ResultCard() {
    Column({ space: 6 }) {
      ForEach(this.testLines, (line: string) => {
        Text(line)
          .fontSize(12.5)
          .fontColor($r('sys.color.font_secondary'))
          .fontFamily('monospace')
          .width('100%')
      }, (line: string) => line)
    }
    .padding(14)
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    .width('100%')
  }
}
