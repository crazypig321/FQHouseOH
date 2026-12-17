/**
 * 书源登录页（长按书源「登录」进入）：
 * 应用内 WebView 打开书源的 loginUrl，用户在页面内完成登录后点「完成登录」，
 * 抓取该站点 Cookie 持久化到 FqLegadoLogin；后续该书源的搜索/发现/详情/目录/
 * 正文请求由后端组装时自动带上 Cookie 头。
 */

import { webview } from '@kit.ArkWeb';
import { promptAction } from '@kit.ArkUI';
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
  private sourceUrl: string = '';
  private loginUrl: string = '';
  private controller: webview.WebviewController = new webview.WebviewController();

  aboutToAppear(): void {
    this.sourceUrl = LegadoLoginParams.sourceUrl;
    this.loginUrl = LegadoLoginParams.loginUrl;
    this.title = LegadoLoginParams.sourceName.length > 0
      ? `登录 ${LegadoLoginParams.sourceName}` : '登录书源';
    // 参数消费后复位，避免下次进入串源
    LegadoLoginParams.sourceUrl = '';
    LegadoLoginParams.sourceName = '';
    LegadoLoginParams.loginUrl = '';
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarOptions(this.title, false),
    }) {
      Stack({ alignContent: Alignment.Bottom }) {
        if (this.loginUrl.length > 0) {
          Web({ src: this.loginUrl, controller: this.controller })
            .width('100%')
            .height('100%')
            .domStorageAccess(true)
            .javaScriptAccess(true)
            .onPageEnd((_event) => {
              this.loading = false;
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
        }

        Button(this.saving ? '正在保存…' : '完成登录')
          .width('70%')
          .height(42)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .borderRadius(21)
          .backgroundColor(appState.accentColor)
          .fontColor(Color.White)
          .margin({ bottom: appState.bottomRect + 24 })
          .onClick((): void => {
            this.finishLogin();
          })
      }
      .width('100%')
      .height('100%')
    }
  }

  /** 抓取登录 Cookie（登录页与书源站两个域名都取，按名合并）并持久化。 */
  private async finishLogin(): Promise<void> {
    if (this.saving) {
      return;
    }
    if (this.loginUrl.length === 0) {
      promptAction.showToast({ message: '该书源未配置登录地址', duration: 1500 });
      return;
    }
    this.saving = true;
    try {
      const merged: Map<string, string> = new Map<string, string>();
      await this.collectCookies(this.loginUrl, merged);
      await this.collectCookies(this.sourceUrl, merged);
      if (merged.size === 0) {
        promptAction.showToast({ message: '未获取到登录信息，请确认已登录后重试', duration: 2000 });
        return;
      }
      const parts: string[] = [];
      merged.forEach((value: string, name: string): void => {
        parts.push(`${name}=${value}`);
      });
      FqLegadoLogin.setCookie(this.sourceUrl, parts.join('; '));
      promptAction.showToast({ message: '登录成功，后续书源请求将带上登录信息', duration: 2000 });
      NavPathUtils.pop();
    } catch (error) {
      promptAction.showToast({ message: '获取登录信息失败，请重试', duration: 2000 });
    } finally {
      this.saving = false;
    }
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
