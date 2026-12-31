/**
 * 离线朗读音色试听播放器：按系统朗读音色（textToSpeech person）合成固定短句 →
 * 临时 AudioRenderer 播完即释放（不经 fqAudioSession）。
 * - 渲染器先 start() 再 write()（未启动渲染器写入会失败/丢弃导致静默无音），
 *   与 TtsEnginesPage 的 FqTtsPreviewPlayer 保持一致；
 * - write 可能只接收部分字节：循环续写剩余 PCM，避免试听只播前半段。
 */

import audio from '@ohos.multimedia.audio';
import { textToSpeech } from '@kit.CoreSpeechKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { FqAudioSession } from './FqAudioSession';

/** 试听 PCM 块（带 sequence 用于乱序重排）。 */
class FqTtsPreviewChunk {
  readonly seq: number;
  readonly data: ArrayBuffer;

  constructor(seq: number, data: ArrayBuffer) {
    this.seq = seq;
    this.data = data;
  }
}

export class FqTtsVoicePreviewPlayer {
  private renderer: audio.AudioRenderer | null = null;
  private engine: textToSpeech.TextToSpeechEngine | null = null;
  /** 会话序号：stop/新试听递增，作废在途合成与播放回调。 */
  private serial: number = 0;

  /** 停止试听并释放引擎与渲染器。 */
  stop(): void {
    this.serial += 1;
    this.releaseRenderer();
    this.releaseEngine();
  }

  /** 用指定音色合成一句短文本并播放（播完自动释放；stop 可随时打断）。 */
  async speak(person: number, text: string, rate: number): Promise<void> {
    this.stop();
    const mySerial: number = this.serial;
    const extraParams: Record<string, Object> = {
      'style': 'interaction-broadcast',
      'locate': 'CN',
      'name': 'FqHouse',
      'isBackStage': true,
    };
    const params: textToSpeech.CreateEngineParams = {
      language: 'zh-CN',
      person: person,
      online: 1,
      extraParams: extraParams,
    };
    const engine: textToSpeech.TextToSpeechEngine = await textToSpeech.createEngine(params);
    if (mySerial !== this.serial) {
      try {
        engine.shutdown();
      } catch (error) {
        // 已被新试听/停止替代，忽略关闭异常
      }
      return;
    }
    this.engine = engine;
    try {
      const pcm: ArrayBuffer = await this.synthesize(engine, mySerial, text, rate);
      if (mySerial !== this.serial) {
        return;
      }
      if (pcm.byteLength === 0) {
        throw new Error('试听合成失败，请稍后重试');
      }
      await this.playPcm(pcm, 16000, 1, mySerial);
    } finally {
      if (mySerial === this.serial) {
        this.releaseEngine();
      }
    }
  }

  /** 系统朗读合成（playType 0 仅合成）：收集 onData PCM 按 sequence 合并。 */
  private synthesize(engine: textToSpeech.TextToSpeechEngine, mySerial: number,
    text: string, rate: number): Promise<ArrayBuffer> {
    return new Promise<ArrayBuffer>((resolve: (value: ArrayBuffer) => void,
      reject: (reason: Error) => void): void => {
      const requestId: string = `fqTtsPreview${Date.now()}${mySerial}`;
      const chunks: FqTtsPreviewChunk[] = [];
      let settled: boolean = false;
      let timer: number = -1;
      const listener: textToSpeech.SpeakListener = {
        onStart: (_requestId: string, _response: textToSpeech.StartResponse): void => {
        },
        onComplete: (reqId: string, response: textToSpeech.CompleteResponse): void => {
          if (reqId !== requestId || settled || response.type !== 0) {
            return;
          }
          settled = true;
          if (timer >= 0) {
            clearTimeout(timer);
          }
          resolve(FqTtsVoicePreviewPlayer.mergeChunks(chunks));
        },
        onStop: (reqId: string, _response: textToSpeech.StopResponse): void => {
          if (reqId !== requestId || settled) {
            return;
          }
          settled = true;
          if (timer >= 0) {
            clearTimeout(timer);
          }
          reject(new Error('试听已停止'));
        },
        onError: (reqId: string, errorCode: number, errorMessage: string): void => {
          if (reqId !== requestId || settled) {
            return;
          }
          settled = true;
          if (timer >= 0) {
            clearTimeout(timer);
          }
          reject(new Error(errorMessage.length > 0 ? errorMessage : `试听失败（${errorCode}）`));
        },
        onData: (reqId: string, audioData: ArrayBuffer,
          response: textToSpeech.SynthesisResponse): void => {
          if (reqId !== requestId || settled) {
            return;
          }
          chunks.push(new FqTtsPreviewChunk(response.sequence, audioData));
        },
      };
      timer = setTimeout((): void => {
        if (settled) {
          return;
        }
        settled = true;
        try {
          engine.stop();
        } catch (error) {
          // 忽略停止异常
        }
        reject(new Error('试听合成超时，请稍后重试'));
      }, 15000);
      engine.setListener(listener);
      const speakExtra: Record<string, Object> = {
        'speed': rate,
        'languageContext': 'zh-CN',
        'playType': 0,
        'queueMode': 1,
        'isBackStage': true,
      };
      const speakParams: textToSpeech.SpeakParams = {
        requestId: requestId,
        extraParams: speakExtra,
      };
      try {
        engine.speak(text, speakParams);
      } catch (error) {
        if (!settled) {
          settled = true;
          if (timer >= 0) {
            clearTimeout(timer);
          }
          const err: BusinessError = error as BusinessError;
          reject(new Error(err.message !== undefined && err.message.length > 0 ? err.message : '试听失败'));
        }
      }
    });
  }

  /** 按 sequence 排序去重后拼接 PCM。 */
  private static mergeChunks(chunks: FqTtsPreviewChunk[]): ArrayBuffer {
    if (chunks.length === 0) {
      return new ArrayBuffer(0);
    }
    const sorted: FqTtsPreviewChunk[] = chunks.slice();
    sorted.sort((a: FqTtsPreviewChunk, b: FqTtsPreviewChunk): number => a.seq - b.seq);
    let total: number = 0;
    let lastSeq: number = -1;
    for (const chunk of sorted) {
      if (chunk.seq <= lastSeq) {
        continue;
      }
      lastSeq = chunk.seq;
      total += chunk.data.byteLength;
    }
    const out: Uint8Array = new Uint8Array(total);
    let offset: number = 0;
    lastSeq = -1;
    for (const chunk of sorted) {
      if (chunk.seq <= lastSeq) {
        continue;
      }
      lastSeq = chunk.seq;
      out.set(new Uint8Array(chunk.data), offset);
      offset += chunk.data.byteLength;
    }
    return out.buffer;
  }

  /** 临时渲染器播放 PCM（先启动再写入 + 循环续写 + 播完释放）。 */
  private async playPcm(pcm: ArrayBuffer, sampleRate: number, channels: number,
    mySerial: number): Promise<void> {
    const samplingRate: audio.AudioSamplingRate | null = FqAudioSession.samplingRateOf(sampleRate);
    const channelMask: audio.AudioChannel | null = FqAudioSession.channelMaskOf(channels);
    if (samplingRate === null || channelMask === null) {
      throw new Error('试听音频格式不受支持');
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
    if (mySerial !== this.serial) {
      renderer.release().catch((): void => {
      });
      return;
    }
    this.renderer = renderer;
    try {
      // 先 start 再写：对未启动的渲染器写入会失败或被丢弃，静默无音
      await renderer.start();
      if (mySerial !== this.serial || this.renderer !== renderer) {
        return;
      }
      let offset: number = 0;
      while (offset < pcm.byteLength && this.renderer === renderer && mySerial === this.serial) {
        const chunk: ArrayBuffer = offset === 0 ? pcm : pcm.slice(offset);
        const written: number = await renderer.write(chunk);
        if (written <= 0) {
          throw new Error('试听播放失败');
        }
        offset += written;
      }
      if (this.renderer !== renderer || mySerial !== this.serial) {
        return;
      }
      const totalFrames: number = Math.floor(pcm.byteLength / (channels * 2));
      const deadline: number = Date.now() + (totalFrames / sampleRate) * 1000 + 8000;
      while (this.renderer === renderer && mySerial === this.serial) {
        let playedFrames: number = 0;
        try {
          playedFrames = renderer.getAudioTimestampInfoSync().framePos;
        } catch (error) {
          playedFrames = 0;
        }
        if (playedFrames >= totalFrames || Date.now() > deadline) {
          break;
        }
        await FqTtsVoicePreviewPlayer.sleep(150);
      }
    } finally {
      if (this.renderer === renderer) {
        this.releaseRenderer();
      }
    }
  }

  private releaseRenderer(): void {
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

  private releaseEngine(): void {
    const engine: textToSpeech.TextToSpeechEngine | null = this.engine;
    this.engine = null;
    if (engine !== null) {
      try {
        if (engine.isBusy()) {
          engine.stop();
        }
      } catch (error) {
        // 忽略停止异常
      }
      try {
        engine.shutdown();
      } catch (error) {
        // 忽略关闭异常
      }
    }
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void): void => {
      setTimeout(resolve, ms);
    });
  }
}
