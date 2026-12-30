/**
 * DeepSeek 网页反代核心（移植鱼书 .fishweb 插件的「网页登录 + OpenAI 兼容接口」能力）：
 * - 由隐藏 Web 宿主（FqDeepSeekWebHost）提供已登录的 chat.deepseek.com 网页上下文；
 * - 通过 ArkTS TCP 服务端监听本机/局域网端口，对外提供 GET /v1/models 与
 *   POST /v1/chat/completions（仅 deepseek-chat、纯文本、单请求串行）；
 * - 每次请求让隐藏 Web 重新打开全新对话页，由注入脚本填写问题并截获流式回复，
 *   经 javaScriptProxy（FqDeepSeekBridge）回传结果；
 * - 不保存登录 Cookie（沿用 ArkWeb 默认 Cookie 容器），不落盘对话内容。
 */

import { socket } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { webview } from '@kit.ArkWeb';
import { fqAsArray, fqAsRecord, fqParseObject, fqStr } from './FqJson';

const TAG: string = 'FqDeepSeekProxy';
/** DeepSeek 对话首页（登录/对话入口）。 */
export const FQ_DEEPSEEK_SITE: string = 'https://chat.deepseek.com/';
/** 新建对话地址：带 fast 模式提示参数，与插件一致。 */
export const FQ_DEEPSEEK_COMPOSER: string =
  'https://chat.deepseek.com/?q=FishReader&mode=default&thinking=0&search=0&autosend=0';
export const FQ_DEEPSEEK_MODEL: string = 'deepseek-chat';
/** 单次网页对话等待上限（ms）。 */
const FQ_DEEPSEEK_ASK_TIMEOUT_MS: number = 30000;
/** 请求体大小上限（字节）与 prompt 字符上限。 */
const FQ_DEEPSEEK_BODY_MAX_BYTES: number = 512 * 1024;
const FQ_DEEPSEEK_PROMPT_MAX_CHARS: number = 16000;
/** HTTP 请求头大小上限（字节）。 */
const FQ_DEEPSEEK_HEADER_MAX_BYTES: number = 64 * 1024;

class FqProxyError extends Error {
  readonly status: number;
  readonly code: string;

  constructor(status: number, code: string, message: string) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

class FqHttpRequest {
  readonly method: string;
  readonly target: string;
  readonly headers: Map<string, string>;
  readonly body: string;

  constructor(method: string, target: string, headers: Map<string, string>, body: string) {
    this.method = method;
    this.target = target;
    this.headers = headers;
    this.body = body;
  }
}

class FqHttpReply {
  readonly status: number;
  readonly contentType: string;
  readonly body: string;

  constructor(status: number, body: string, contentType: string = 'application/json; charset=utf-8') {
    this.status = status;
    this.body = body;
    this.contentType = contentType;
  }
}

class FqConnState {
  readonly chunks: Uint8Array[] = [];
  total: number = 0;
  handled: boolean = false;
}

export class FqDeepSeekProxy {
  private static readonly instance: FqDeepSeekProxy = new FqDeepSeekProxy();

  private controller: webview.WebviewController | null = null;
  private server: socket.TCPSocketServer | null = null;
  private connections: Set<socket.TCPSocketConnection> = new Set<socket.TCPSocketConnection>();
  private connStates: Map<number, FqConnState> = new Map<number, FqConnState>();
  private running: boolean = false;
  private port: number = 0;
  private password: string = '';
  private working: boolean = false;
  private pendingPrompt: string = '';
  private pendingResolve: ((text: string) => void) | null = null;
  private pendingReject: ((error: FqProxyError) => void) | null = null;
  private pendingTimer: number = -1;
  private pollTimer: number = -1;
  private pollFailLogged: boolean = false;
  private notice: string = '';
  private listener: (() => void) | null = null;

  public static get(): FqDeepSeekProxy {
    return FqDeepSeekProxy.instance;
  }

  public attachController(controller: webview.WebviewController): void {
    this.controller = controller;
  }

  public detachController(controller: webview.WebviewController): void {
    if (this.controller === controller) {
      this.controller = null;
    }
  }

  public setListener(listener: (() => void) | null): void {
    this.listener = listener;
  }

  public isRunning(): boolean {
    return this.running;
  }

  public isWorking(): boolean {
    return this.working;
  }

  public getPort(): number {
    return this.port;
  }

  public getPassword(): string {
    return this.password;
  }

  public getNotice(): string {
    return this.notice;
  }

  private notify(): void {
    const callback: (() => void) | null = this.listener;
    if (callback !== null) {
      try {
        callback();
      } catch (error) {
        // 页面监听异常不影响反代服务
      }
    }
  }

  private setNotice(message: string): void {
    this.notice = message;
    this.notify();
  }

  // ---------------------------------------------------------------------------
  // 网页请求调度
  // ---------------------------------------------------------------------------

  /** 隐藏宿主页面加载完成：注入本次问题并开始轮询网页回传的结果。 */
  public onWebPageEnd(controller: webview.WebviewController): void {
    if (this.pendingReject === null) {
      return;
    }
    this.injectPrompt(controller);
    this.schedulePoll(controller, 150);
  }

  private injectPrompt(controller: webview.WebviewController): void {
    let literal: string = JSON.stringify(this.pendingPrompt);
    literal = literal.split('\u2028').join('\\u2028').split('\u2029').join('\\u2029');
    const script: string =
      `if(document.documentElement){document.documentElement.setAttribute('data-fqds-prompt',${literal});} void 0;`;
    controller.runJavaScript(script).then((_result: string): void => {
      hilog.info(0x0001, TAG, `prompt injected, length=${this.pendingPrompt.length}`);
    }).catch((error: Object): void => {
      hilog.warn(0x0001, TAG, `inject prompt failed: ${error}`);
    });
  }

  private schedulePoll(controller: webview.WebviewController, delayMs: number): void {
    if (this.pollTimer >= 0 || this.pendingResolve === null) {
      return;
    }
    this.pollTimer = setTimeout((): void => {
      this.pollOnce(controller);
    }, delayMs);
  }

  private pollOnce(controller: webview.WebviewController): void {
    this.pollTimer = -1;
    if (this.pendingResolve === null) {
      return;
    }
    controller.runJavaScript(
      '(function(){var e=document.getElementById("__fqds_result");return e?e.textContent:"";})()'
    ).then((raw: string): void => {
      if (this.pendingResolve === null) {
        return;
      }
      let text: string = raw === null || raw === undefined ? '' : raw.trim();
      // runJavaScript 返回的是 JSON 编码后的结果（字符串带引号且转义），先解码一层。
      if (text.length > 0 && text.startsWith('"')) {
        try {
          const decoded: Object | null = JSON.parse(text);
          if (typeof decoded === 'string') {
            text = decoded.trim();
          }
        } catch (error) {
          // 非 JSON 字符串结果，按原文继续
        }
      }
      if (text.length > 0) {
        const rec: Record<string, Object> | null = fqParseObject(text);
        if (rec !== null) {
          if (rec['error'] !== undefined) {
            const code: string = fqStr(rec, 'error');
            hilog.info(0x0001, TAG, `web result error: ${code}`);
            this.failPending(FqDeepSeekProxy.errorOf(code.length > 0 ? code : 'reply'));
            return;
          }
          this.completePending(fqStr(rec, 'text'));
          return;
        }
      }
      this.schedulePoll(controller, 200);
    }).catch((error: Object): void => {
      if (!this.pollFailLogged) {
        this.pollFailLogged = true;
        hilog.warn(0x0001, TAG, `poll runJavaScript failed: ${error}`);
      }
      if (this.pendingResolve !== null) {
        this.schedulePoll(controller, 300);
      }
    });
  }

  private completePending(text: string): void {
    const resolve: ((text: string) => void) | null = this.pendingResolve;
    if (resolve === null) {
      return;
    }
    const reply: string = text.trim();
    if (reply.length === 0) {
      this.failPending(new FqProxyError(502, 'reply', FqDeepSeekProxy.messageOf('reply')));
      return;
    }
    this.clearPending();
    resolve(reply);
  }

  public notifyWebError(message: string): void {
    if (this.pendingReject !== null) {
      this.failPending(new FqProxyError(502, 'browser',
        message.length > 0 ? `网页加载失败：${message}` : FqDeepSeekProxy.messageOf('browser')));
    }
  }

  private failPending(error: FqProxyError): void {
    const reject: ((error: FqProxyError) => void) | null = this.pendingReject;
    if (reject === null) {
      return;
    }
    this.clearPending();
    reject(error);
  }

  private clearPending(): void {
    if (this.pendingTimer >= 0) {
      clearTimeout(this.pendingTimer);
      this.pendingTimer = -1;
    }
    if (this.pollTimer >= 0) {
      clearTimeout(this.pollTimer);
      this.pollTimer = -1;
    }
    this.pendingPrompt = '';
    this.pendingResolve = null;
    this.pendingReject = null;
    this.working = false;
    this.notify();
  }

  private static messageOf(code: string): string {
    if (code === 'login') {
      return '对话窗口跳转到登录页。请先点「登录 DeepSeek」完成登录。';
    }
    if (code === 'unauthorized') {
      return 'DeepSeek 返回 401，登录已失效。请重新登录。';
    }
    if (code === 'forbidden') {
      return 'DeepSeek 返回 403，网页请求被拒绝。请在官网检查是否需要额外验证。';
    }
    if (code === 'input') {
      return '未找到可用的输入框。请检查登录状态和网站是否可访问。';
    }
    if (code === 'session') {
      return '网页没有进入新对话，已停止发送。';
    }
    if (code === 'send') {
      return '网页未发出对话请求。请检查登录状态、页面按钮或网络。';
    }
    if (code === 'payload') {
      return '网页请求格式不符，已拦截发送。';
    }
    if (code === 'rate') {
      return 'DeepSeek 请求过于频繁，请稍后重试。';
    }
    if (code === 'upstream') {
      return 'DeepSeek 请求失败，请检查网络或账号状态。';
    }
    if (code === 'mode') {
      return '上游返回的思考或搜索状态异常，已丢弃回复。';
    }
    if (code === 'reply') {
      return '未能读取完整的 DeepSeek 正文，请检查网页状态。';
    }
    if (code === 'busy') {
      return '另一个请求正在处理，请稍后重试。';
    }
    if (code === 'timeout') {
      return '等待 DeepSeek 超时，请缩短请求后重试。';
    }
    if (code === 'closed') {
      return '服务已停止。';
    }
    if (code === 'browser') {
      return '网页加载失败或已取消，请检查网络。';
    }
    return '未能读取完整的 DeepSeek 正文，请检查网页状态。';
  }

  private static errorOf(code: string): FqProxyError {
    if (code === 'rate' || code === 'busy') {
      return new FqProxyError(429, code, FqDeepSeekProxy.messageOf(code));
    }
    if (code === 'timeout') {
      return new FqProxyError(504, code, FqDeepSeekProxy.messageOf(code));
    }
    if (code === 'unauthorized') {
      return new FqProxyError(401, code, FqDeepSeekProxy.messageOf(code));
    }
    if (code === 'forbidden') {
      return new FqProxyError(403, code, FqDeepSeekProxy.messageOf(code));
    }
    if (code === 'closed') {
      return new FqProxyError(503, code, FqDeepSeekProxy.messageOf(code));
    }
    return new FqProxyError(502, code, FqDeepSeekProxy.messageOf(code));
  }

  /** 发起一次 DeepSeek 网页对话（串行，复用隐藏 Web 组件的登录态）。 */
  public async ask(prompt: string): Promise<string> {
    if (this.working) {
      throw new FqProxyError(429, 'busy', FqDeepSeekProxy.messageOf('busy'));
    }
    const controller: webview.WebviewController | null = this.controller;
    if (controller === null) {
      throw new FqProxyError(502, 'browser', FqDeepSeekProxy.messageOf('browser'));
    }
    this.working = true;
    this.pendingPrompt = prompt;
    this.pollFailLogged = false;
    hilog.info(0x0001, TAG, `ask start, length=${prompt.length}`);
    this.notify();
    return new Promise<string>((resolve: (text: string) => void, reject: (error: FqProxyError) => void): void => {
      this.pendingResolve = resolve;
      this.pendingReject = reject;
      this.pendingTimer = setTimeout((): void => {
        this.failPending(FqDeepSeekProxy.errorOf('timeout'));
      }, FQ_DEEPSEEK_ASK_TIMEOUT_MS);
      try {
        controller.loadUrl(FQ_DEEPSEEK_COMPOSER);
      } catch (error) {
        this.failPending(new FqProxyError(502, 'browser', FqDeepSeekProxy.messageOf('browser')));
      }
    });
  }

  /** 测试对话：验证登录态与网页链路是否可用。 */
  public async testChat(): Promise<string> {
    const text: string = await this.ask('请只回复“连接成功”。');
    this.setNotice(`已收到回复：${text.substring(0, 120)}`);
    return text;
  }

  // ---------------------------------------------------------------------------
  // 本地 HTTP 服务
  // ---------------------------------------------------------------------------

  public async start(port: number, password: string): Promise<void> {
    if (this.running) {
      return;
    }
    const srv: socket.TCPSocketServer = socket.constructTCPSocketServerInstance();
    srv.on('connect', (connection: socket.TCPSocketConnection): void => {
      this.onConnect(connection);
    });
    srv.on('error', (error: BusinessError): void => {
      hilog.warn(0x0001, TAG, `tcp server error: ${error.message}`);
    });
    const address: socket.NetAddress = {
      address: '0.0.0.0',
      port: port,
      family: 1
    };
    await srv.listen(address);
    this.server = srv;
    this.port = port;
    this.password = password;
    this.running = true;
    this.setNotice('');
  }

  public async stop(): Promise<void> {
    if (!this.running && this.server === null) {
      return;
    }
    this.running = false;
    this.port = 0;
    this.password = '';
    if (this.pendingReject !== null) {
      this.failPending(new FqProxyError(503, 'closed', FqDeepSeekProxy.messageOf('closed')));
    }
    const server: socket.TCPSocketServer | null = this.server;
    this.server = null;
    this.connections.forEach((connection: socket.TCPSocketConnection): void => {
      connection.close().catch((_error: BusinessError): void => {
      });
    });
    this.connections.clear();
    this.connStates.clear();
    if (server !== null) {
      try {
        await server.close();
      } catch (error) {
        // 已停止或未监听时忽略
      }
    }
    this.setNotice('');
  }

  private onConnect(connection: socket.TCPSocketConnection): void {
    this.connections.add(connection);
    const state: FqConnState = new FqConnState();
    this.connStates.set(connection.clientId, state);
    connection.on('message', (info: socket.SocketMessageInfo): void => {
      this.onMessage(connection, state, info);
    });
    connection.on('close', (): void => {
      this.connections.delete(connection);
      this.connStates.delete(connection.clientId);
    });
  }

  private onMessage(connection: socket.TCPSocketConnection, state: FqConnState,
    info: socket.SocketMessageInfo): void {
    if (state.handled) {
      return;
    }
    const chunk: Uint8Array = new Uint8Array(info.message);
    state.chunks.push(chunk);
    state.total += chunk.length;
    const all: Uint8Array = new Uint8Array(state.total);
    let offset: number = 0;
    for (const part of state.chunks) {
      all.set(part, offset);
      offset += part.length;
    }
    const headerEnd: number = FqDeepSeekProxy.findHeaderEnd(all);
    if (headerEnd < 0) {
      if (all.length > FQ_DEEPSEEK_HEADER_MAX_BYTES) {
        state.handled = true;
        this.sendReply(connection, this.errorReply(new FqProxyError(431, 'header_too_large', '请求头过大。')));
      }
      return;
    }
    let request: FqHttpRequest;
    try {
      request = FqDeepSeekProxy.parseRequest(all, headerEnd);
    } catch (error) {
      state.handled = true;
      const proxyError: FqProxyError = error instanceof FqProxyError ? error
        : new FqProxyError(400, 'invalid_request', '请求格式无效。');
      this.sendReply(connection, this.errorReply(proxyError));
      return;
    }
    const contentLength: number = FqDeepSeekProxy.contentLengthOf(request.headers);
    if (contentLength < 0) {
      state.handled = true;
      this.sendReply(connection, this.errorReply(new FqProxyError(400, 'invalid_request', 'Content-Length 无效。')));
      return;
    }
    if (contentLength > FQ_DEEPSEEK_BODY_MAX_BYTES) {
      state.handled = true;
      this.sendReply(connection, this.errorReply(new FqProxyError(413, 'too_large', '请求体超过 512 KiB。')));
      return;
    }
    if (all.length < headerEnd + 4 + contentLength) {
      return;
    }
    const bodyBytes: Uint8Array = all.subarray(headerEnd + 4, headerEnd + 4 + contentLength);
    const body: string = FqDeepSeekProxy.decodeUtf8(bodyBytes);
    state.handled = true;
    const complete: FqHttpRequest =
      new FqHttpRequest(request.method, request.target, request.headers, body);
    this.handleRequest(complete).then((reply: FqHttpReply): void => {
      this.sendReply(connection, reply);
    }).catch((): void => {
      this.sendReply(connection, this.errorReply(new FqProxyError(502, 'upstream', 'DeepSeek 请求失败，请检查网络或账号状态。')));
    });
  }

  private static findHeaderEnd(bytes: Uint8Array): number {
    for (let i: number = 0; i + 3 < bytes.length; i++) {
      if (bytes[i] === 13 && bytes[i + 1] === 10 && bytes[i + 2] === 13 && bytes[i + 3] === 10) {
        return i;
      }
    }
    return -1;
  }

  private static decodeUtf8(bytes: Uint8Array): string {
    const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
    return decoder.decodeWithStream(bytes);
  }

  private static parseRequest(all: Uint8Array, headerEnd: number): FqHttpRequest {
    const headerText: string = FqDeepSeekProxy.decodeUtf8(all.subarray(0, headerEnd));
    const lines: string[] = headerText.split('\r\n');
    if (lines.length === 0) {
      throw new FqProxyError(400, 'invalid_request', '请求格式无效。');
    }
    const first: string[] = lines[0].split(' ');
    if (first.length < 2) {
      throw new FqProxyError(400, 'invalid_request', '请求格式无效。');
    }
    const headers: Map<string, string> = new Map<string, string>();
    for (let i: number = 1; i < lines.length; i++) {
      const line: string = lines[i];
      const sep: number = line.indexOf(':');
      if (sep <= 0) {
        continue;
      }
      headers.set(line.substring(0, sep).trim().toLowerCase(), line.substring(sep + 1).trim());
    }
    return new FqHttpRequest(first[0].trim().toUpperCase(), first[1].trim(), headers, '');
  }

  private static contentLengthOf(headers: Map<string, string>): number {
    const transfer: string | undefined = headers.get('transfer-encoding');
    if (transfer !== undefined && transfer.toLowerCase().includes('chunked')) {
      return -1;
    }
    const raw: string | undefined = headers.get('content-length');
    if (raw === undefined) {
      return 0;
    }
    const parsed: number = Number.parseInt(raw, 10);
    if (!Number.isFinite(parsed) || parsed < 0) {
      return -1;
    }
    return parsed;
  }

  private sendReply(connection: socket.TCPSocketConnection, reply: FqHttpReply): void {
    const reason: string = FqDeepSeekProxy.reasonOf(reply.status);
    const encoder: util.TextEncoder = new util.TextEncoder();
    const bodyBytes: Uint8Array = encoder.encodeInto(reply.body);
    const head: string = `HTTP/1.1 ${reply.status} ${reason}\r\n`
      + `Content-Type: ${reply.contentType}\r\n`
      + `Content-Length: ${bodyBytes.length}\r\n`
      + 'Cache-Control: no-store\r\n'
      + 'Connection: close\r\n\r\n';
    const option: socket.TCPSendOptions = { data: head + reply.body };
    connection.send(option).catch((_error: BusinessError): void => {
    }).finally((): void => {
      connection.close().catch((_error: BusinessError): void => {
      });
    });
  }

  private static reasonOf(status: number): string {
    if (status === 200) {
      return 'OK';
    }
    if (status === 400) {
      return 'Bad Request';
    }
    if (status === 401) {
      return 'Unauthorized';
    }
    if (status === 403) {
      return 'Forbidden';
    }
    if (status === 404) {
      return 'Not Found';
    }
    if (status === 413) {
      return 'Payload Too Large';
    }
    if (status === 429) {
      return 'Too Many Requests';
    }
    if (status === 431) {
      return 'Request Header Fields Too Large';
    }
    if (status === 503) {
      return 'Service Unavailable';
    }
    if (status === 504) {
      return 'Gateway Timeout';
    }
    return 'Internal Server Error';
  }

  private errorReply(error: FqProxyError): FqHttpReply {
    const errBody: Record<string, Object> = {};
    errBody['message'] = error.message;
    errBody['type'] = error.status >= 500 ? 'server_error'
      : (error.status === 429 ? 'rate_limit_error' : 'invalid_request_error');
    errBody['code'] = error.code;
    const root: Record<string, Object> = {};
    root['error'] = errBody;
    return new FqHttpReply(error.status, JSON.stringify(root));
  }

  private async handleRequest(request: FqHttpRequest): Promise<FqHttpReply> {
    try {
      if (!this.running) {
        throw new FqProxyError(503, 'closed', FqDeepSeekProxy.messageOf('closed'));
      }
      const auth: string = request.headers.get('authorization') ?? '';
      if (this.password.length === 0 || !/^Bearer /i.test(auth) || auth.substring(7) !== this.password) {
        throw new FqProxyError(401, 'invalid_api_key', '请在 API Key 中填写服务访问密码。');
      }
      const path: string = request.target.split('?')[0];
      if (path === '/v1/models' && request.method === 'GET') {
        return this.modelsReply();
      }
      if (path !== '/v1/chat/completions' || request.method !== 'POST') {
        throw new FqProxyError(404, 'not_found', '接口不存在。');
      }
      const parsed: Record<string, Object> | null = fqParseObject(request.body);
      if (parsed === null) {
        throw new FqProxyError(400, 'invalid_json', '请求体应为 JSON。');
      }
      const stream: boolean = parsed['stream'] === true;
      const prompt: string = FqDeepSeekProxy.toPrompt(parsed);
      if (!this.running) {
        throw new FqProxyError(503, 'closed', FqDeepSeekProxy.messageOf('closed'));
      }
      const startedAt: number = Date.now();
      const text: string = await this.ask(prompt);
      this.setNotice(`最近一次请求成功，用时 ${((Date.now() - startedAt) / 1000).toFixed(1)} 秒。`);
      return FqDeepSeekProxy.completionReply(text, stream);
    } catch (error) {
      const proxyError: FqProxyError = error instanceof FqProxyError ? error
        : new FqProxyError(502, 'upstream', FqDeepSeekProxy.messageOf('upstream'));
      if (this.running && proxyError.status >= 500) {
        this.setNotice(proxyError.message);
      }
      return this.errorReply(proxyError);
    }
  }

  private modelsReply(): FqHttpReply {
    const model: Record<string, Object> = {};
    model['id'] = FQ_DEEPSEEK_MODEL;
    model['object'] = 'model';
    model['created'] = 0;
    model['owned_by'] = 'deepseek';
    const data: Object[] = [model];
    const root: Record<string, Object> = {};
    root['object'] = 'list';
    root['data'] = data;
    return new FqHttpReply(200, JSON.stringify(root));
  }

  private static completionReply(text: string, stream: boolean): FqHttpReply {
    const id: string = `chatcmpl-fish-${Date.now()}`;
    const created: number = Math.floor(Date.now() / 1000);
    if (!stream) {
      const message: Record<string, Object> = {};
      message['role'] = 'assistant';
      message['content'] = text;
      const choice: Record<string, Object> = {};
      choice['index'] = 0;
      choice['message'] = message;
      choice['finish_reason'] = 'stop';
      const choices: Object[] = [choice];
      const root: Record<string, Object> = {};
      root['id'] = id;
      root['object'] = 'chat.completion';
      root['created'] = created;
      root['model'] = FQ_DEEPSEEK_MODEL;
      root['choices'] = choices;
      return new FqHttpReply(200, JSON.stringify(root));
    }
    const firstDelta: Record<string, Object> = {};
    firstDelta['role'] = 'assistant';
    const contentDelta: Record<string, Object> = {};
    contentDelta['content'] = text;
    const chunks: string[] = [];
    chunks.push(FqDeepSeekProxy.streamChunk(id, created, firstDelta, null));
    chunks.push(FqDeepSeekProxy.streamChunk(id, created, contentDelta, null));
    chunks.push(FqDeepSeekProxy.streamChunk(id, created, FqDeepSeekProxy.emptyDelta(), 'stop'));
    chunks.push('data: [DONE]\n\n');
    return new FqHttpReply(200, chunks.join(''), 'text/event-stream; charset=utf-8');
  }

  private static streamChunk(id: string, created: number, delta: Record<string, Object>,
    finishReason: string | null): string {
    const choice: Record<string, Object | null> = {};
    choice['index'] = 0;
    choice['delta'] = delta;
    choice['finish_reason'] = finishReason;
    const choices: Object[] = [choice];
    const chunk: Record<string, Object> = {};
    chunk['id'] = id;
    chunk['object'] = 'chat.completion.chunk';
    chunk['created'] = created;
    chunk['model'] = FQ_DEEPSEEK_MODEL;
    chunk['choices'] = choices;
    return `data: ${JSON.stringify(chunk)}\n\n`;
  }

  private static emptyDelta(): Record<string, Object> {
    const delta: Record<string, Object> = {};
    return delta;
  }

  /** 将 OpenAI messages 合并为单段文本 prompt，并校验模型/参数边界。 */
  private static toPrompt(rec: Record<string, Object>): string {
    if (fqStr(rec, 'model') !== FQ_DEEPSEEK_MODEL) {
      throw new FqProxyError(404, 'model_not_found', '仅支持 deepseek-chat。');
    }
    const streamRaw: Object | undefined = rec['stream'];
    if (streamRaw !== undefined && typeof streamRaw !== 'boolean') {
      throw new FqProxyError(400, 'invalid_request', 'stream 只能是布尔值。');
    }
    const toolsRaw: Object | undefined = rec['tools'];
    const tools: Object[] | null = fqAsArray(toolsRaw);
    const functionsRaw: Object | undefined = rec['functions'];
    const functions: Object[] | null = fqAsArray(functionsRaw);
    if ((tools !== null && tools.length > 0) || (functions !== null && functions.length > 0)) {
      throw new FqProxyError(400, 'invalid_request', '仅支持单条文本回复，不支持工具调用。');
    }
    const nRaw: Object | undefined = rec['n'];
    if (nRaw !== undefined && nRaw !== null && (typeof nRaw !== 'number' || nRaw !== 1)) {
      throw new FqProxyError(400, 'invalid_request', '仅支持单条文本回复，不支持工具调用。');
    }
    const messages: Object[] | null = fqAsArray(rec['messages']);
    if (messages === null || messages.length === 0) {
      throw new FqProxyError(400, 'invalid_request', 'messages 需要至少一条消息。');
    }
    const lines: string[] = [];
    for (const messageValue of messages) {
      const item: Record<string, Object> | null = fqAsRecord(messageValue);
      if (item === null) {
        throw new FqProxyError(400, 'invalid_request', '消息格式无效。');
      }
      const role: string = fqStr(item, 'role');
      const name: string = FqDeepSeekProxy.roleLabel(role);
      if (name.length === 0) {
        throw new FqProxyError(400, 'invalid_request', '不支持该消息角色。');
      }
      const contentRaw: Object | undefined = item['content'];
      let value: string = '';
      const parts: Object[] | null = fqAsArray(contentRaw);
      if (parts !== null) {
        const texts: string[] = [];
        for (const partValue of parts) {
          const part: Record<string, Object> | null = fqAsRecord(partValue);
          if (part === null || fqStr(part, 'type') !== 'text') {
            throw new FqProxyError(400, 'invalid_request', '只支持纯文本消息。');
          }
          const textRaw: Object | undefined = part['text'];
          if (typeof textRaw !== 'string') {
            throw new FqProxyError(400, 'invalid_request', '只支持纯文本消息。');
          }
          texts.push(textRaw);
        }
        value = texts.join('\n');
      } else if (typeof contentRaw === 'string') {
        value = contentRaw;
      } else {
        throw new FqProxyError(400, 'invalid_request', '只支持纯文本消息。');
      }
      value = value.split('\r\n').join('\n').split('\r').join('\n').trim();
      if (value.length === 0) {
        throw new FqProxyError(400, 'invalid_request', '消息正文不能为空。');
      }
      lines.push(`${name}|${value}`);
    }
    let prompt: string;
    if (lines.length === 1) {
      prompt = lines[0].substring(lines[0].indexOf('|') + 1);
    } else {
      const blocks: string[] = [];
      for (const line of lines) {
        const sep: number = line.indexOf('|');
        blocks.push(`【${line.substring(0, sep)}】\n${line.substring(sep + 1)}`);
      }
      blocks.push('【助手】\n请直接回答最后一条请求。');
      prompt = blocks.join('\n\n');
    }
    if (prompt.length > FQ_DEEPSEEK_PROMPT_MAX_CHARS) {
      throw new FqProxyError(413, 'too_long', '对话合计最多 16000 个字符。');
    }
    return prompt;
  }

  private static roleLabel(role: string): string {
    if (role === 'system') {
      return '系统';
    }
    if (role === 'developer') {
      return '开发者';
    }
    if (role === 'user') {
      return '用户';
    }
    if (role === 'assistant') {
      return '助手';
    }
    return '';
  }
}
