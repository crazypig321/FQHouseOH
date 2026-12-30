/**
 * DeepSeek 网页反代页（设置-服务-DeepSeek 网页反代）：
 * - 登录 DeepSeek 网页（内嵌 Web，登录态与隐藏宿主共用 Cookie）；
 * - 启动/停止本地 OpenAI 兼容反代服务（端口 + 访问密码）；
 * - 展示本机/局域网 Base URL、API Key 与模型，可一键写入语音 AI 说话人识别配置；
 * - 站点文案与能力对齐鱼书 .fishweb 插件「DeepSeek 网页反代」。
 */

import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { connection } from '@kit.NetworkKit';
import { pasteboard, BusinessError } from '@kit.BasicServicesKit';
import { CommonNav } from '../../view/CommonNav';
import { FqTitleBarOptions } from '../../model/FqNavModels';
import { CommonLoading } from '../../view/CommonCom';
import { FqColorUtils } from '../../utils/FqColorUtils';
import { appState } from '../../entryability/AppState';
import { FQ_ROW_DIVIDER_INSET } from '../../view/FqPageConst';
import { FqDeepSeekPrefs, FQ_DEEPSEEK_DEFAULT_PORT } from '../../core/FqDeepSeekPrefs';
import { FqDeepSeekBgTask } from '../../core/FqDeepSeekBgTask';
import {
  FqDeepSeekProxy,
  FQ_DEEPSEEK_MODEL,
  FQ_DEEPSEEK_SITE
} from '../../core/FqDeepSeekProxy';
import { FqVoiceAiConfig, FqVoiceCastStore } from '../../core/FqVoiceCast';

/** 标题栏下方内容起始偏移。 */
const FQ_DEEPSEEK_TOP_INSET: number = 56;

@Builder
function fqDeepSeekEmptyContent() {
}

/** 卡片壳（与设置页/本地接口页同体系）。 */
@ComponentV2
struct FqDeepSeekCard {
  @BuilderParam content: () => void = fqDeepSeekEmptyContent;

  build() {
    Column() {
      this.content()
    }
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    .width('100%')
  }
}

/** 输入行（标签 + 输入框）：独立 @Param/@Event 绑定，避免 @Builder 快照丢输入。 */
@ComponentV2
struct FqDeepSeekInputRow {
  @Param label: string = '';
  @Param text: string = '';
  @Param placeholder: string = '';
  @Param isPassword: boolean = false;
  @Param inputEnabled: boolean = true;
  @Event onTextChange: (value: string) => void = (_value: string): void => {
  };

  build() {
    Row({ space: 12 }) {
      Text(this.label)
        .fontSize(14.5)
        .fontColor($r('sys.color.font_primary'))
        .width(86)
      TextInput({ text: this.text, placeholder: this.placeholder })
        .layoutWeight(1)
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .borderRadius(10)
        .type(this.isPassword ? InputType.Password : InputType.Normal)
        .enabled(this.inputEnabled)
        .onChange((value: string): void => {
          this.onTextChange(value);
        })
    }
    .padding({ left: 14, right: 14, top: 8, bottom: 8 })
    .width('100%')
  }
}

@ComponentV2
export struct DeepSeekProxyPage {
  private scroller: Scroller = new Scroller();
  private loginController: webview.WebviewController = new webview.WebviewController();
  private listener: (() => void) | null = null;
  @Local portText: string = `${FQ_DEEPSEEK_DEFAULT_PORT}`;
  @Local password: string = '';
  @Local running: boolean = false;
  @Local working: boolean = false;
  @Local busy: boolean = false;
  @Local testing: boolean = false;
  @Local notice: string = '点「登录 DeepSeek」在页面内完成登录，再点「测试对话」确认可用。';
  @Local message: string = '';
  @Local messageError: boolean = false;
  @Local lanAddresses: string[] = [];
  @Local showLoginWeb: boolean = false;
  @Local loginLoading: boolean = true;
  @Local loginError: string = '';

  aboutToAppear(): void {
    FqDeepSeekPrefs.init(getContext(this));
    this.portText = `${FqDeepSeekPrefs.getPort()}`;
    this.password = FqDeepSeekPrefs.getPassword();
    if (this.password.length === 0) {
      const generated: string = `fq-${Date.now().toString(36)}${Math.random().toString(36).substring(2, 6)}`;
      this.password = generated;
      FqDeepSeekPrefs.setPassword(generated);
    }
    this.listener = (): void => {
      this.syncState();
    };
    FqDeepSeekProxy.get().setListener(this.listener);
    this.syncState();
    this.refreshLanAddresses();
  }

  aboutToDisappear(): void {
    FqDeepSeekProxy.get().setListener(null);
    this.listener = null;
  }

  private syncState(): void {
    const proxy: FqDeepSeekProxy = FqDeepSeekProxy.get();
    this.running = proxy.isRunning();
    this.working = proxy.isWorking();
    const current: string = proxy.getNotice();
    if (current.length > 0) {
      this.notice = current;
    }
  }

  private refreshLanAddresses(): void {
    this.detectLanAddresses().then((ips: string[]): void => {
      this.lanAddresses = ips;
    });
  }

  private async detectLanAddresses(): Promise<string[]> {
    try {
      const netHandle: connection.NetHandle = await connection.getDefaultNet();
      const props: connection.ConnectionProperties =
        await connection.getConnectionProperties(netHandle);
      const found: string[] = [];
      for (const link of props.linkAddresses) {
        const ip: string = link.address.address;
        if (this.isUsableLanIp(ip)) {
          found.push(ip);
        }
      }
      found.sort((a: string, b: string): number => this.lanIpRank(a) - this.lanIpRank(b));
      return found;
    } catch (error) {
      return [];
    }
  }

  private isUsableLanIp(ip: string): boolean {
    if (ip.length === 0 || ip.includes(':')) {
      return false;
    }
    if (ip.startsWith('127.') || ip.startsWith('169.254.') || ip.startsWith('0.')) {
      return false;
    }
    return true;
  }

  private lanIpRank(ip: string): number {
    if (ip.startsWith('192.168.')) {
      return 0;
    }
    if (ip.startsWith('10.')) {
      return 1;
    }
    if (ip.startsWith('172.')) {
      return 2;
    }
    return 3;
  }

  private port(): number {
    return Number.parseInt(this.portText.trim(), 10);
  }

  private localBaseUrl(): string {
    const port: number = this.running ? FqDeepSeekProxy.get().getPort() : this.port();
    return `http://127.0.0.1:${Number.isFinite(port) && port > 0 ? port : FQ_DEEPSEEK_DEFAULT_PORT}/v1`;
  }

  private lanBaseUrl(ip: string): string {
    const port: number = this.running ? FqDeepSeekProxy.get().getPort() : this.port();
    return `http://${ip}:${Number.isFinite(port) && port > 0 ? port : FQ_DEEPSEEK_DEFAULT_PORT}/v1`;
  }

  private apiKeyText(): string {
    return this.running ? FqDeepSeekProxy.get().getPassword() : this.password;
  }

  private serviceStatusText(): string {
    if (this.working) {
      return '请求中';
    }
    return this.running ? '运行中' : '未启动';
  }

  private statusTint(): string {
    return this.running ? '#FF10B981' : '#FFF43F5E';
  }

  private openLogin(): void {
    if (this.running || this.busy || this.testing) {
      return;
    }
    this.loginLoading = true;
    this.loginError = '';
    this.showLoginWeb = true;
    try {
      this.loginController.loadUrl(FQ_DEEPSEEK_SITE);
    } catch (error) {
      this.loginError = '无法打开 DeepSeek 网页';
      this.loginLoading = false;
    }
  }

  private completeLogin(): void {
    this.showLoginWeb = false;
    this.loginLoading = false;
    this.notice = '正在检查登录状态…';
    this.runTest();
  }

  private async runTest(): Promise<void> {
    if (this.testing) {
      return;
    }
    this.testing = true;
    this.notice = '正在请求 DeepSeek…';
    try {
      const text: string = await FqDeepSeekProxy.get().testChat();
      this.notice = `收到回复 · ${text.substring(0, 120)}`;
    } catch (error) {
      this.notice = error instanceof Error ? error.message : '测试失败，请稍后重试';
    } finally {
      this.testing = false;
      this.syncState();
    }
  }

  private async toggleService(): Promise<void> {
    if (this.busy) {
      return;
    }
    const portRaw: string = this.portText.trim();
    if (!/^\d{1,5}$/.test(portRaw)) {
      this.setMessage('端口范围为 1 至 65535。', true);
      return;
    }
    const port: number = Number.parseInt(portRaw, 10);
    if (port < 1 || port > 65535) {
      this.setMessage('端口范围为 1 至 65535。', true);
      return;
    }
    const passwordRaw: string = this.password.trim();
    if (passwordRaw.length === 0) {
      this.setMessage('请先填写访问密码。', true);
      return;
    }
    if (!/^[\x21-\x7e]+$/.test(passwordRaw) || passwordRaw.length > 64) {
      this.setMessage('API Key 请使用英文字母、数字或半角符号，不含空格（最多 64 字符）。', true);
      return;
    }
    this.busy = true;
    this.setMessage('', false);
    try {
      const proxy: FqDeepSeekProxy = FqDeepSeekProxy.get();
      if (this.running) {
        await proxy.stop();
        FqDeepSeekBgTask.release();
        this.setMessage('已停止接收请求。', false);
      } else {
        this.portText = `${port}`;
        this.password = passwordRaw;
        FqDeepSeekPrefs.setPort(port);
        FqDeepSeekPrefs.setPassword(passwordRaw);
        await proxy.start(port, passwordRaw);
        const bgContext: common.UIAbilityContext | null = appState.abilityContext;
        if (bgContext !== null) {
          FqDeepSeekBgTask.acquire(bgContext);
        }
        this.setMessage('服务已启动，可切到其他应用或退到后台使用。', false);
        this.refreshLanAddresses();
      }
    } catch (error) {
      this.setMessage(error instanceof Error ? error.message : '操作失败，请检查端口是否被占用。', true);
    } finally {
      this.busy = false;
      this.syncState();
    }
  }

  private setMessage(text: string, isError: boolean): void {
    this.message = text;
    this.messageError = isError;
  }

  private fillAiConfig(): void {
    const existing: FqVoiceAiConfig = FqVoiceCastStore.getAiConfig();
    const config: FqVoiceAiConfig = new FqVoiceAiConfig(
      this.localBaseUrl(),
      this.apiKeyText(),
      FQ_DEEPSEEK_MODEL,
      existing.mode,
      existing.emotionEnabled);
    FqVoiceCastStore.setAiConfig(config);
    this.toast('已写入 AI 说话人识别配置');
  }

  private copyText(label: string, text: string): void {
    if (text.length === 0) {
      return;
    }
    const data: pasteboard.PasteData =
      pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setData(data)
      .then((): void => {
        this.toast(`已复制${label}`);
      })
      .catch((_error: BusinessError): void => {
        this.toast('复制失败');
      });
  }

  private toast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message: message, duration: 1500 });
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarOptions('DeepSeek 网页反代', false),
      scroller: this.scroller,
      navBlurRadius: 0,
      showBrandGradient: false,
      pageBackgroundColor: $r('sys.color.background_primary')
    }) {
      if (this.showLoginWeb) {
        this.LoginWebView()
      } else {
        List({ space: 12 }) {
          ListItem() {
            FqDeepSeekCard() {
              this.LoginCardContent()
            }
          }
          ListItem() {
            FqDeepSeekCard() {
              this.ServiceCardContent()
            }
          }
          ListItem() {
            FqDeepSeekCard() {
              this.AddressCardContent()
            }
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 10, bottom: 40 })
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .contentStartOffset(appState.topRect + FQ_DEEPSEEK_TOP_INSET)
        .contentEndOffset(appState.bottomRect + 24)
      }
    }
  }

  /** 登录网页全屏容器（Web + 完成登录按钮）。 */
  @Builder
  private LoginWebView() {
    Stack({ alignContent: Alignment.Bottom }) {
      Web({ src: FQ_DEEPSEEK_SITE, controller: this.loginController })
        .width('100%')
        .height('100%')
        .domStorageAccess(true)
        .javaScriptAccess(true)
        .fileAccess(true)
        .mixedMode(MixedMode.All)
        .darkMode(WebDarkMode.Auto)
        .forceDarkAccess(true)
        .onPageBegin((_event): void => {
          this.loginLoading = true;
          this.loginError = '';
        })
        .onPageEnd((_event): void => {
          this.loginLoading = false;
        })
        .onErrorReceive((event): void => {
          this.loginLoading = false;
          if (event !== undefined && event.error !== undefined) {
            this.loginError = `${event.error.getErrorInfo()}（code=${event.error.getErrorCode()}）`;
          } else {
            this.loginError = '页面加载失败';
          }
        })

      if (this.loginLoading) {
        Column() {
          CommonLoading({ sizeValue: 28, loadColor: appState.accentColor })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .hitTestBehavior(HitTestMode.None)
      }

      if (this.loginError.length > 0) {
        Column({ space: 12 }) {
          Text('登录页打开失败')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text(this.loginError)
            .fontSize(12.5)
            .fontColor($r('sys.color.font_secondary'))
            .textAlign(TextAlign.Center)
            .maxLines(4)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 24, right: 24 })
          Button('重新加载')
            .height(36)
            .fontSize(14)
            .borderRadius(18)
            .backgroundColor(appState.accentColor)
            .fontColor(Color.White)
            .onClick((): void => {
              this.loginError = '';
              this.loginLoading = true;
              try {
                this.loginController.loadUrl(FQ_DEEPSEEK_SITE);
              } catch (error) {
                this.loginError = '无法重新加载登录页';
                this.loginLoading = false;
              }
            })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('sys.color.background_primary'))
      }

      Button('完成登录')
        .width('62%')
        .height(40)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .borderRadius(20)
        .backgroundColor(appState.accentColor)
        .fontColor(Color.White)
        .margin({ bottom: appState.bottomRect + 8 })
        .onClick((): void => {
          this.completeLogin();
        })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  private RowDivider(marginL: Length = FQ_ROW_DIVIDER_INSET) {
    Divider()
      .strokeWidth(0.6)
      .color($r('sys.color.comp_divider'))
      .margin({ left: marginL, right: 12 })
  }

  /** 登录卡：登录状态 + 登录/测试按钮 + 提示。 */
  @Builder
  private LoginCardContent() {
    Column() {
      Row({ space: 12 }) {
        Stack() {
          SymbolGlyph($r('sys.symbol.lightbulb'))
            .fontSize(17)
            .fontColor(['#FF8B5CF6'])
        }
        .width(34)
        .height(34)
        .borderRadius(10)
        .backgroundColor(FqColorUtils.withOpacity('#FF8B5CF6', 0.12))

        Column({ space: 3 }) {
          Text('DeepSeek 网页')
            .fontSize(14.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text(this.working ? '正在等待网页回复…' : '登录后可在应用内提供 OpenAI 兼容接口')
            .fontSize(11.5)
            .fontColor($r('sys.color.font_secondary'))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.testing || this.working) {
          CommonLoading({ sizeValue: 15, loadColor: $r('sys.color.font_secondary') })
        }
      }
      .padding({ left: 14, right: 14, top: 11, bottom: 11 })
      .width('100%')

      Row({ space: 10 }) {
        Button('登录 DeepSeek')
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .borderRadius(20)
          .backgroundColor(appState.accentColor)
          .fontColor(Color.White)
          .enabled(!this.running && !this.busy && !this.testing && !this.working)
          .onClick((): void => {
            this.openLogin();
          })
        Button('测试对话')
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .borderRadius(20)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .fontColor($r('sys.color.font_primary'))
          .enabled(!this.running && !this.busy && !this.testing && !this.working)
          .onClick((): void => {
            this.runTest();
          })
      }
      .padding({ left: 14, right: 14, top: 12, bottom: 2 })
      .width('100%')

      Text(this.notice)
        .fontSize(11.5)
        .fontColor($r('sys.color.font_secondary'))
        .lineHeight(17)
        .padding({ left: 14, right: 14, top: 8, bottom: 12 })
        .width('100%')
    }
    .width('100%')
  }

  /** 服务卡：端口/密码设置 + 启停按钮 + 结果提示。 */
  @Builder
  private ServiceCardContent() {
    Column() {
      Row({ space: 12 }) {
        Stack() {
          SymbolGlyph($r('sys.symbol.scope'))
            .fontSize(17)
            .fontColor([this.statusTint()])
        }
        .width(34)
        .height(34)
        .borderRadius(10)
        .backgroundColor(FqColorUtils.withOpacity(this.statusTint(), 0.12))

        Column({ space: 3 }) {
          Text('反代服务')
            .fontSize(14.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
          Text(this.serviceStatusText())
            .fontSize(11.5)
            .fontColor($r('sys.color.font_secondary'))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.busy) {
          CommonLoading({ sizeValue: 15, loadColor: $r('sys.color.font_secondary') })
        }
      }
      .padding({ left: 14, right: 14, top: 11, bottom: 11 })
      .width('100%')

      FqDeepSeekInputRow({
        label: '端口',
        text: this.portText,
        placeholder: '8765',
        isPassword: false,
        inputEnabled: !this.running && !this.busy,
        onTextChange: (value: string): void => {
          this.portText = value;
        }
      })
      this.RowDivider(12)
      FqDeepSeekInputRow({
        label: '访问密码',
        text: this.password,
        placeholder: 'API Key（无空格）',
        isPassword: true,
        inputEnabled: !this.running && !this.busy,
        onTextChange: (value: string): void => {
          this.password = value;
        }
      })

      Row() {
        Button(this.busy ? '处理中…' : (this.running ? '停止服务' : '启动服务'))
          .width('100%')
          .height(46)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .borderRadius(12)
          .backgroundColor(this.running ? $r('sys.color.warning') : appState.accentColor)
          .fontColor(Color.White)
          .enabled(!this.busy)
          .onClick((): void => {
            this.toggleService();
          })
      }
      .padding({ left: 14, right: 14, top: 12 })
      .width('100%')

      if (this.message.length > 0) {
        Text(this.message)
          .fontSize(11.5)
          .fontColor(this.messageError ? $r('sys.color.warning') : $r('sys.color.font_secondary'))
          .lineHeight(17)
          .padding({ left: 14, right: 14, top: 8, bottom: 2 })
          .width('100%')
      }
      Row()
        .height(12)
        .width('100%')
    }
    .width('100%')
  }

  /** 地址卡：本机/局域网 Base URL、API Key、模型 + 写入 AI 配置。 */
  @Builder
  private AddressCardContent() {
    Column() {
      this.AddressEntryRow('本机 Base URL', this.localBaseUrl())
      this.RowDivider()
      ForEach(this.lanAddresses, (ip: string, index: number) => {
        this.AddressEntryRow('局域网 Base URL', this.lanBaseUrl(ip))
        if (index < this.lanAddresses.length - 1) {
          this.RowDivider()
        }
      }, (ip: string) => `deepseek_lan_${ip}`)
      if (this.lanAddresses.length > 0) {
        this.RowDivider()
      }
      this.AddressEntryRow('API Key', this.apiKeyText())
      this.RowDivider()
      this.AddressEntryRow('模型', FQ_DEEPSEEK_MODEL)
      this.RowDivider()

      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.doc_text_on_doc_text'))
          .fontSize(14)
          .fontColor([$r('sys.color.font_tertiary')])
        Text('写入语音 AI 说话人识别配置（保留现有识别方式与情绪开关）')
          .fontSize(12.5)
          .fontColor($r('sys.color.font_secondary'))
          .layoutWeight(1)
      }
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .width('100%')
      .onClick((): void => {
        this.fillAiConfig();
      })
    }
    .width('100%')
  }

  @Builder
  private AddressEntryRow(title: string, value: string) {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.doc_text_on_doc_text'))
          .fontSize(17)
          .fontColor(['#FF0EA5E9'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF0EA5E9', 0.12))

      Column({ space: 3 }) {
        Text(title)
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text(value)
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      SymbolGlyph($r('sys.symbol.doc_text_on_doc_text'))
        .fontSize(14)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick((): void => {
      this.copyText(title, value);
    })
  }
}
