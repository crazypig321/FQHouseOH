/**
 * DeepSeek 隐藏 Web 宿主（常驻 Index 根 Stack，1×1 透明）：
 * - 与登录页共用 ArkWeb 默认 Cookie 容器，承载已登录的 chat.deepseek.com 会话；
 * - 页面文档开始加载时注入 deepseek_inject.js，由脚本填写问题并截获流式回复；
 * - 通过 javaScriptProxy 注册 fqDeepSeek 桥接对象，把问题与结果回传 FqDeepSeekProxy。
 */

import { webview } from '@kit.ArkWeb';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FqDeepSeekProxy } from '../core/FqDeepSeekProxy';

const TAG: string = 'FqDeepSeekWebHost';

@ComponentV2
export struct FqDeepSeekWebHost {
  private controller: webview.WebviewController = new webview.WebviewController();
  @Local scripts: ScriptItem[] = [];

  aboutToAppear(): void {
    this.loadInjectScript();
  }

  aboutToDisappear(): void {
    FqDeepSeekProxy.get().detachController(this.controller);
  }

  private loadInjectScript(): void {
    const context: common.Context = getContext(this);
    context.resourceManager.getRawFileContent('deepseek_inject.js').then((data: Uint8Array): void => {
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
      const text: string = decoder.decodeWithStream(data);
      const item: ScriptItem = {
        script: text,
        // 宿主只加载 chat.deepseek.com，脚本内再校验 origin；用通配规则确保注入
        scriptRules: ['*']
      };
      this.scripts = [item];
    }).catch((error: Object): void => {
      hilog.error(0x0001, TAG, `load deepseek_inject.js failed: ${error}`);
    });
  }

  build() {
    if (this.scripts.length > 0) {
      Web({ src: 'about:blank', controller: this.controller })
        .width(1)
        .height(1)
        .opacity(0.01)
        .hitTestBehavior(HitTestMode.None)
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .mixedMode(MixedMode.All)
        .darkMode(WebDarkMode.Auto)
        .javaScriptOnDocumentStart(this.scripts)
        .onControllerAttached((): void => {
          FqDeepSeekProxy.get().attachController(this.controller);
        })
        .onPageEnd((_event): void => {
          FqDeepSeekProxy.get().onWebPageEnd(this.controller);
        })
        .onErrorReceive((event): void => {
          if (event !== undefined && event.error !== undefined) {
            FqDeepSeekProxy.get().notifyWebError(
              `${event.error.getErrorInfo()}（code=${event.error.getErrorCode()}）`);
          }
        })
    }
  }
}
