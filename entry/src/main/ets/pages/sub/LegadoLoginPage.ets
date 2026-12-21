/**
 * 书源登录页（长按书源「登录」进入）：
 * 应用内 WebView 打开书源的 loginUrl，用户在页面内完成登录后点「完成登录」，
 * 抓取该站点 Cookie 持久化到 FqLegadoLogin；后续该书源的搜索/发现/详情/目录/
 * 正文请求由后端组装时自动带上 Cookie 头。
 */

import { webview } from '@kit.ArkWeb';

import { CommonNav } from '../../view/CommonNav';
import { FqTitleBarOptions, LegadoLoginParams } from '../../model/FqNavModels';
import { FqLegadoLogin } from '../../core/FqLegadoLogin';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { appState } from '../../entryability/AppState';

@ComponentV2
export struct LegadoLoginPage {
  @Local title: string = '登录书源';
  @Local loading: boolean = true;
  @Local saving: boolean = false;
  /** 页面加载失败原因（证书/网络/内核等），用于诊断「打不开 Web」。 */
  @Local loadError: string = '';
  private sourceUrl: string = '';
  private loginUrl: string = '';
  private userAgent: string = '';
  private controller: webview.WebviewController = new webview.WebviewController();

  aboutToAppear(): void {
    this.sourceUrl = LegadoLoginParams.sourceUrl;
    this.loginUrl = LegadoLoginParams.loginUrl;
    this.userAgent = LegadoLoginParams.userAgent;
    this.title = LegadoLoginParams.sourceName.length > 0
      ? `登录 ${LegadoLoginParams.sourceName}` : '登录书源';
    // 参数消费后复位，避免下次进入串源
    LegadoLoginParams.sourceUrl = '';
    LegadoLoginParams.sourceName = '';
    LegadoLoginParams.loginUrl = '';
    LegadoLoginParams.userAgent = '';
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarOptions(this.title, false),
      // 登录页是网页容器：顶部不启用滚动渐变模糊（否则状态栏区域糊成一片看不清），
      // 页面底色用主题背景；Web 内容深色模式跟随系统
      navBlurRadius: 0,
      showBrandGradient: false,
      pageBackgroundColor: $r('sys.color.background_primary'),
    }) {
      Stack({ alignContent: Alignment.Bottom }) {
        if (this.loginUrl.length > 0) {
          // Web 直接铺满：仅顶部用容器 padding 避让状态栏+标题栏；
          // 底部延伸进安全区（网页可滑动），不用 List / contentEndOffset
          Web({ src: this.loginUrl, controller: this.controller })
            .width('100%')
            .height('100%')
            .domStorageAccess(true)
            .javaScriptAccess(true)
            .fileAccess(true)
            .mixedMode(MixedMode.All)
            .darkMode(WebDarkMode.Auto)
            .forceDarkAccess(true)
            .userAgent(this.userAgent)
            .onPageBegin((_event) => {
              this.loading = true;
              this.loadError = '';
            })
            .onPageEnd((_event) => {
              this.loading = false;
            })
            .onErrorReceive((event) => {
              this.loading = false;
              if (event !== undefined && event.error !== undefined) {
                this.loadError = `${event.error.getErrorInfo()}（code=${event.error.getErrorCode()}）`;
              } else {
                this.loadError = '页面加载失败';
              }
            })
        } else {
          Column({ space: 8 }) {
            Text('该书源未配置登录地址')
              .fontSize(14)
              .fontColor($r('sys.color.font_secondary'))
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        }

        if (this.loading && this.loginUrl.length > 0) {
          Column() {
            LoadingProgress()
              .width(30)
              .height(30)
              .color(appState.accentColor)
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          // 加载遮罩不拦截点击：否则「完成登录」按钮会像没反应
          .hitTestBehavior(HitTestMode.None)
        }

        if (this.loadError.length > 0) {
          Column({ space: 14 }) {
            Text('登录页打开失败')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.font_primary'))
            Text(this.loadError)
              .fontSize(13)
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
                this.loadError = '';
                this.loading = true;
                try {
                  this.controller.loadUrl(this.loginUrl);
                } catch (error) {
                  this.loadError = '无法重新加载登录页';
                  this.loading = false;
                }
              })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor($r('sys.color.background_primary'))
        }

        Button(this.saving ? '正在保存…' : '完成登录')
          .width('62%')
          .height(40)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .borderRadius(20)
          .backgroundColor(appState.accentColor)
          .fontColor(Color.White)
          .margin({ bottom: appState.bottomRect + 8 })
          .onClick((): void => {
            this.finishLogin();
          })
      }
      // 顶部避让状态栏 + 标题栏；底部不加 padding，Web 延伸进底部安全区
     // .padding({ top: this.topInset() })
      .width('100%')
      .height('100%')
    }
  }

  /** 顶部避让高度：状态栏 + 标题栏（与 CommonNav 标题栏 56vp 对齐）。 */
  private topInset(): number {
    return appState.topRect + 56;
  }

  /** 抓取登录 Cookie（登录页与书源站两个域名都取，按名合并）并持久化。 */
  private async finishLogin(): Promise<void> {
    if (this.saving) {
      return;
    }
    if (this.loginUrl.length === 0) {
      this.toast('该书源未配置登录地址');
      return;
    }
    if (this.loading) {
      this.toast('登录页还在加载，请稍候再点「完成登录」');
      return;
    }
    this.saving = true;
    try {
      const merged: Map<string, string> = new Map<string, string>();
      // 当前停留页优先（登录后可能跳转到站点首页/个人页）
      try {
        await this.collectCookies(this.controller.getUrl(), merged);
      } catch (error) {
        // 取当前页地址失败忽略
      }
      await this.collectCookies(this.loginUrl, merged);
      await this.collectCookies(this.sourceUrl, merged);
      if (merged.size === 0) {
        this.toast('未获取到登录信息：请先在页面中完成登录（或等待页面加载完成）');
        return;
      }
      const parts: string[] = [];
      merged.forEach((value: string, name: string): void => {
        parts.push(`${name}=${value}`);
      });
      FqLegadoLogin.setCookie(this.sourceUrl, parts.join('; '));
      this.toast('登录成功，后续书源请求将带上登录信息');
      NavPathUtils.pop();
    } catch (error) {
      this.toast('获取登录信息失败，请重试');
    } finally {
      this.saving = false;
    }
  }

  /** 页面内轻提示（用组件 UIContext；全局 promptAction 在 V2 组件里可能静默失效）。 */
  private toast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
  }

  /** 取某地址的 Cookie 串并按「名=值」拆解合并（同名后者覆盖）。 */
  private async collectCookies(url: string, merged: Map<string, string>): Promise<void> {
    if (url.trim().length === 0) {
      return;
    }
    const cookie: string = await webview.WebCookieManager.fetchCookie(url);
    if (cookie.trim().length === 0) {
      return;
    }
    for (const part of cookie.split(';')) {
      const trimmed: string = part.trim();
      const sep: number = trimmed.indexOf('=');
      if (sep > 0) {
        merged.set(trimmed.substring(0, sep).trim(), trimmed.substring(sep + 1).trim());
      }
    }
  }
}
