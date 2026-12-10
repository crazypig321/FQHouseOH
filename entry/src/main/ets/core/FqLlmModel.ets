/**
 * 端侧 LLM 模型下载与管理（听书分角色识别的端侧档）。
 *
 * - 精选目录只挂本项目评测选定的模型（Qwen3-4B-Instruct-2507-MNN，
 *   1.7B/1.5B 级推理质量不达标不上架），不提供通用模型市场；
 * - 模型文件落公共下载目录 Download/<包名>/models/<dirName>/
 *   （复用 FqCacheExport 目录体系，卸载重装不重下），公共目录不可用时
 *   回退沙箱 filesDir/models/<dirName>/；
 * - 下载：http 流式 + .part 断点续传（Range 续下，服务器不支持 Range
 *   时整文件重下）+ 逐文件大小校验 + 3 次重试 + 可取消；
 * - 「清除所有数据」经 clearAllForDataClean 显式清理公共/沙箱模型目录
 *   （FqDataCleaner 调用，2.3GB 可重下资产不残留）。
 */

import http from '@ohos.net.http';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fqEnsureDownloadSubdir } from './FqCacheExport';

const TAG: string = 'FqLlmModel';

/** ModelScope 模型仓库直链前缀。 */
const MODELSCOPE_URL_BASE: string = 'https://modelscope.cn/models/';

/** 单模型文件清单项：文件名 + 期望字节数（大小校验）。 */
export interface FqLlmModelFileSpec {
  name: string;
  bytes: number;
}

/** 精选模型规格。 */
export interface FqLlmModelSpec {
  id: string;
  title: string;
  description: string;
  repo: string;
  dirName: string;
  totalBytes: number;
  files: FqLlmModelFileSpec[];
}

/** 端侧识别精选模型：Qwen3-4B-Instruct-2507-MNN（x64 批处理评测主要角色 87.5% 命中的选定型）。 */
export const FQ_LLM_MODEL_QWEN3_4B: FqLlmModelSpec = {
  id: 'qwen3-4b-instruct-2507',
  title: 'Qwen3-4B（端侧说话人识别）',
  description: '分角色朗读端侧识别模型，约 2.3GB，需 8GB 以上内存设备',
  repo: 'MNN/Qwen3-4B-Instruct-2507-MNN',
  dirName: 'Qwen3-4B-Instruct-2507-MNN',
  totalBytes: 407 + 3286 + 4109888 + 1558936 + 2458506930,
  files: [
    { name: 'config.json', bytes: 407 },
    { name: 'llm_config.json', bytes: 3286 },
    { name: 'tokenizer.mtok', bytes: 4109888 },
    { name: 'llm.mnn', bytes: 1558936 },
    { name: 'llm.mnn.weight', bytes: 2458506930 },
  ],
};

/** 下载进度回调参数：累计已下载字节 / 总字节 / 当前文件序号（0 起）/ 文件总数。 */
export interface FqLlmDownloadProgress {
  bytesDone: number;
  totalBytes: number;
  fileIndex: number;
  fileCount: number;
}

let resolvedModelsRoot: string = '';
let activeClient: http.HttpRequest | null = null;
let downloadCancelled: boolean = false;
let downloadBusy: boolean = false;

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: (v: void) => void): void => {
    setTimeout((): void => {
      resolve();
    }, ms);
  });
}

export class FqLlmModel {
  /** 精选模型目录（当前仅一款）。 */
  public static catalog(): FqLlmModelSpec[] {
    return [FQ_LLM_MODEL_QWEN3_4B];
  }

  /** 按 id 查精选模型；未知 id 返回 null。 */
  public static specById(id: string): FqLlmModelSpec | null {
    for (const spec of FqLlmModel.catalog()) {
      if (spec.id === id) {
        return spec;
      }
    }
    return null;
  }

  /** 模型根目录：公共 Download/<包名>/models/，失败回退沙箱 filesDir/models/。 */
  public static async modelsRoot(context: common.Context): Promise<string> {
    if (resolvedModelsRoot.length > 0) {
      return resolvedModelsRoot;
    }
    try {
      const root: string = await fqEnsureDownloadSubdir(context, 'models');
      resolvedModelsRoot = root;
      return root;
    } catch (error) {
      const fallback: string = `${context.filesDir}/models`;
      try {
        if (!fs.accessSync(fallback)) {
          fs.mkdirSync(fallback, true);
        }
      } catch (mkdirError) {
        hilog.error(0x0001, TAG, `fallback models root mkdir failed: ${mkdirError}`);
      }
      resolvedModelsRoot = fallback;
      hilog.warn(0x0001, TAG, `public models root unavailable, fallback to sandbox`);
      return fallback;
    }
  }

  /** 单个模型的安装目录。 */
  public static async modelDir(context: common.Context, spec: FqLlmModelSpec): Promise<string> {
    return `${await FqLlmModel.modelsRoot(context)}/${spec.dirName}`;
  }

  /** 模型是否已完整安装（全部文件存在且大小精确匹配）。 */
  public static async isInstalled(context: common.Context, spec: FqLlmModelSpec): Promise<boolean> {
    let dir: string;
    try {
      dir = await FqLlmModel.modelDir(context, spec);
    } catch (error) {
      return false;
    }
    try {
      if (!fs.accessSync(`${dir}/config.json`)) {
        return false;
      }
      for (const file of spec.files) {
        const path: string = `${dir}/${file.name}`;
        if (!fs.accessSync(path) || fs.statSync(path).size !== file.bytes) {
          return false;
        }
      }
      return true;
    } catch (error) {
      return false;
    }
  }

  /** 删除模型（含 .part 残留）；目录不存在视为成功。 */
  public static async uninstall(context: common.Context, spec: FqLlmModelSpec): Promise<boolean> {
    try {
      const dir: string = await FqLlmModel.modelDir(context, spec);
      if (fs.accessSync(dir)) {
        fs.rmdirSync(dir);
      }
      return true;
    } catch (error) {
      hilog.error(0x0001, TAG, `uninstall ${spec.id} failed: ${error}`);
      return false;
    }
  }

  /** 取消进行中的下载（保留 .part 断点）。 */
  public static cancelDownload(): void {
    downloadCancelled = true;
    if (activeClient !== null) {
      try {
        activeClient.destroy();
      } catch (error) {
        // 销毁失败由请求 Promise 兜底
      }
    }
  }

  /** 是否有下载进行中。 */
  public static isDownloading(): boolean {
    return downloadBusy;
  }

  /**
   * 下载/续装模型（幂等：已完整文件跳过，.part 断点续传）。
   * 成功返回 true；取消/失败返回 false（.part 保留可续）。
   */
  public static async download(context: common.Context, spec: FqLlmModelSpec,
    onProgress: (progress: FqLlmDownloadProgress) => void): Promise<boolean> {
    if (downloadBusy) {
      return false;
    }
    downloadBusy = true;
    downloadCancelled = false;
    try {
      return await FqLlmModel.downloadInternal(context, spec, onProgress);
    } finally {
      downloadBusy = false;
      activeClient = null;
    }
  }

  /** 「清除所有数据」：清理公共 + 沙箱两处模型根目录。 */
  public static async clearAllForDataClean(context: common.Context): Promise<boolean> {
    let ok: boolean = true;
    try {
      const root: string = await FqLlmModel.modelsRoot(context);
      if (fs.accessSync(root)) {
        fs.rmdirSync(root);
      }
    } catch (error) {
      ok = false;
      hilog.error(0x0001, TAG, `clear public models root failed: ${error}`);
    }
    try {
      const sandboxRoot: string = `${context.filesDir}/models`;
      if (fs.accessSync(sandboxRoot)) {
        fs.rmdirSync(sandboxRoot);
      }
    } catch (error) {
      ok = false;
      hilog.error(0x0001, TAG, `clear sandbox models root failed: ${error}`);
    }
    resolvedModelsRoot = '';
    return ok;
  }

  private static async downloadInternal(context: common.Context, spec: FqLlmModelSpec,
    onProgress: (progress: FqLlmDownloadProgress) => void): Promise<boolean> {
    const root: string = await FqLlmModel.modelsRoot(context);
    const dir: string = `${root}/${spec.dirName}`;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (error) {
      hilog.error(0x0001, TAG, `model dir mkdir failed: ${dir}`);
      return false;
    }
    let bytesDone: number = 0;
    for (let index = 0; index < spec.files.length; index++) {
      const file: FqLlmModelFileSpec = spec.files[index];
      const finalPath: string = `${dir}/${file.name}`;
      const partPath: string = `${dir}/${file.name}.part`;
      if (FqLlmModel.fileMatches(finalPath, file.bytes)) {
        bytesDone += file.bytes;
        onProgress({
          bytesDone: bytesDone,
          totalBytes: spec.totalBytes,
          fileIndex: index,
          fileCount: spec.files.length,
        });
        continue;
      }
      let ok: boolean = false;
      for (let attempt = 0; attempt < 3 && !ok; attempt++) {
        if (downloadCancelled) {
          return false;
        }
        const fromScratch: boolean = attempt > 0 && !FqLlmModel.partLooksSane(partPath, file.bytes);
        if (fromScratch) {
          FqLlmModel.unlinkQuiet(partPath);
        }
        ok = await FqLlmModel.downloadFile(
          `${MODELSCOPE_URL_BASE}${spec.repo}/resolve/master/${file.name}`,
          partPath, file.bytes, bytesDone, spec.totalBytes, index, spec.files.length, onProgress);
        if (!ok && !downloadCancelled) {
          await sleep(1000);
        }
      }
      if (!ok) {
        return false;
      }
      try {
        if (fs.accessSync(finalPath)) {
          fs.unlinkSync(finalPath);
        }
        fs.renameSync(partPath, finalPath);
      } catch (error) {
        hilog.error(0x0001, TAG, `rename part failed: ${file.name}: ${error}`);
        return false;
      }
      bytesDone += file.bytes;
    }
    return true;
  }

  /** 文件存在且大小精确匹配。 */
  private static fileMatches(path: string, expectedBytes: number): boolean {
    try {
      return fs.accessSync(path) && fs.statSync(path).size === expectedBytes;
    } catch (error) {
      return false;
    }
  }

  /** .part 是否可续（存在且不超期望大小）。 */
  private static partLooksSane(partPath: string, expectedBytes: number): boolean {
    try {
      return fs.accessSync(partPath) && fs.statSync(partPath).size <= expectedBytes;
    } catch (error) {
      return false;
    }
  }

  private static unlinkQuiet(path: string): void {
    try {
      if (fs.accessSync(path)) {
        fs.unlinkSync(path);
      }
    } catch (error) {
      // 清理失败由整文件重下覆盖
    }
  }

  /**
   * 单文件流式下载到 .part（APPEND 追加写，Range 续下），完成校验大小。
   * 服务器忽略 Range 回 200 全量时尾部大小校验不通过，上层重试删 part 重下自愈。
   */
  private static async downloadFile(url: string, partPath: string, expectedBytes: number,
    bytesDoneBefore: number, totalBytes: number, fileIndex: number, fileCount: number,
    onProgress: (progress: FqLlmDownloadProgress) => void): Promise<boolean> {
    let existing: number = 0;
    if (FqLlmModel.partLooksSane(partPath, expectedBytes)) {
      existing = fs.statSync(partPath).size;
    } else {
      FqLlmModel.unlinkQuiet(partPath);
    }
    const header: Record<string, string> = { 'User-Agent': 'FQHouseOH' };
    if (existing > 0) {
      header['Range'] = `bytes=${existing}-`;
    }
    const client: http.HttpRequest = http.createHttp();
    activeClient = client;
    let file: fs.File | null = null;
    let failed: boolean = false;
    client.on('dataReceive', (chunk: ArrayBuffer): void => {
      if (failed || file === null) {
        failed = true;
        return;
      }
      try {
        fs.writeSync(file.fd, chunk);
      } catch (error) {
        failed = true;
      }
    });
    client.on('dataReceiveProgress', (info: http.DataReceiveProgressInfo): void => {
      if (failed) {
        return;
      }
      onProgress({
        bytesDone: bytesDoneBefore + existing + info.receiveSize,
        totalBytes: totalBytes,
        fileIndex: fileIndex,
        fileCount: fileCount,
      });
    });
    try {
      file = fs.openSync(partPath,
        existing > 0 ? fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.APPEND
          : fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      const code: number = await client.requestInStream(url, {
        header: header,
        connectTimeout: 15000,
        readTimeout: 60000,
      });
      const okCode: boolean = (existing > 0 && code === 206) || (existing === 0 && code >= 200 && code < 300);
      if (failed || !okCode) {
        return false;
      }
      const finalSize: number = fs.statSync(partPath).size;
      if (finalSize !== expectedBytes) {
        hilog.warn(0x0001, TAG,
          `size mismatch ${partPath}: got ${finalSize} expect ${expectedBytes}`);
        return false;
      }
      return true;
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0001, TAG, `download file failed: ${partPath} code=${err.code}`);
      return false;
    } finally {
      client.off('dataReceive');
      client.off('dataReceiveProgress');
      client.destroy();
      if (activeClient === client) {
        activeClient = null;
      }
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (error) {
          // 句柄关闭失败不影响断点
        }
      }
    }
  }
}
