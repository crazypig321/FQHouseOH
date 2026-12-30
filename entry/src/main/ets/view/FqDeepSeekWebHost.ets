/**
 * 网页反代隐藏 Web 宿主（常驻 Index 根 Stack，1×1 透明）：
 * - 与登录页共用 ArkWeb 默认 Cookie/存储容器，承载已登录的 chat.deepseek.com / chat.z.ai 会话；
 * - 页面文档开始加载时注入 deepseek_inject.js 与 zhipu_inject.js（各自校验 origin），
 *   由脚本提交问题并截获流式回复；结果写入隐藏 DOM 节点，由 FqDeepSeekProxy 轮询读取。
 */

import { webview } from '@kit.ArkWeb';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FqDeepSeekProxy, fqDeepSeekCaptchaState } from '../core/FqDeepSeekProxy';
import { appState } from '../entryability/AppState';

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
    const names: string[] = ['deepseek_inject.js', 'zhipu_inject.js'];
    const jobs: Promise<string>[] = [];
    for (const name of names) {
      jobs.push(context.resourceManager.getRawFileContent(name)
        .then((data: Uint8Array): string => {
          const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
          return decoder.decodeWithStream(data);
        }));
    }
    Promise.all(jobs).then((texts: string[]): void => {
      const items: ScriptItem[] = [];
      for (const text of texts) {
        const item: ScriptItem = {
          script: text,
          // 宿主只加载目标对话站点，脚本内再校验 origin；用通配规则确保注入
          scriptRules: ['*']
        };
        items.push(item);
      }
      this.scripts = items;
    }).catch((error: Object): void => {
      hilog.error(0x0001, TAG, `load inject scripts failed: ${error}`);
    });
  }

  build() {
    if (this.scripts.length > 0) {
      Stack({ alignContent: Alignment.TopEnd }) {
        Web({ src: 'about:blank', controller: this.controller })
          .width('100%')
          .height('100%')
          .opacity(fqDeepSeekCaptchaState.visible ? 1 : 0.01)
          .hitTestBehavior(fqDeepSeekCaptchaState.visible ? HitTestMode.Default : HitTestMode.None)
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

        if (fqDeepSeekCaptchaState.visible) {
          Button('取消验证')
            .height(32)
            .fontSize(13)
            .borderRadius(16)
            .backgroundColor('#B3000000')
            .fontColor(Color.White)
            .margin({ top: appState.topRect + 10, right: 14 })
            .onClick((): void => {
              FqDeepSeekProxy.get().cancelCaptcha();
            })
        }
      }
      .width('100%')
      .height('100%')
      .hitTestBehavior(fqDeepSeekCaptchaState.visible ? HitTestMode.Default : HitTestMode.None)
    }
  }
}
