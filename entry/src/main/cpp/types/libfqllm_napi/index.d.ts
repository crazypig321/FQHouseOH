/**
 * fqllm_napi 原生模块类型声明。
 * 实现见 fqllm-napi/fqllm_napi.cpp（MNN-LLM NAPI 薄封装，
 * 链接 libMNN.so / libMNN_Express.so / libllm.so 预编译库）。
 */

/** 单次 submit 的推理结果与性能统计（计数直读 LlmContext，微秒）。 */
export interface FqLlmResult {
  /** 模型输出文本（单发 user 消息，已过 chat template）。 */
  text: string;
  /** 本次 prefill 的 prompt token 数。 */
  promptLen: number;
  /** 本次生成的 token 数。 */
  genLen: number;
  /** prefill 累计耗时（微秒）。 */
  prefillUs: number;
  /** decode 累计耗时（微秒）。 */
  decodeUs: number;
  /** 模型加载耗时（微秒，重加载计入首次 submit）。 */
  loadUs: number;
  /** 首 token 耗时（微秒）。 */
  ttfaUs: number;
  /** LlmStatus：0 运行中 / 1 正常完成 / 2 达 maxNewTokens / 4 内部错误 / 5 超时。 */
  status: number;
}

/** 创建推理会话（Llm::createLLM(<modelDir>/config.json)，重加载惰性到首次 submit）。 */
export const createSession: (modelDir: string, configJson?: string) => number;

/** 提交单条 user prompt，后台线程推理，同会话内串行。 */
export const submit: (sessionId: number, prompt: string, maxNewTokens?: number) => Promise<FqLlmResult>;

/** 清空会话历史（跨批次单发调用前必调，防 KV 累积）。 */
export const reset: (sessionId: number) => boolean;

/** 销毁会话并释放全部模型内存（约 3.5GB 量级；仅在本会话空闲时调用）。 */
export const destroySession: (sessionId: number) => boolean;

/** 设置 MNN 前缀 KV 缓存文件（共享 few-shot 前缀加速，文件由调用方保证可写）。 */
export const setPrefixCacheFile: (sessionId: number, fileName: string) => boolean;
