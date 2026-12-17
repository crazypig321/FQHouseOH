/**
 * 书源登录态（应用内 WebView 登录抓取的 Cookie，按书源地址隔离）：
 * - 持久化 fq_legado_login（已登记「清除所有数据」；会话凭证不进备份链路）；
 * - EntryAbility 启动 init 预载到内存，FqBackend 组装 legado 请求时同步注入
 *   source.header 的 Cookie（搜索/发现/详情/目录/正文全链路生效）。
 */

import preferences from '@ohos.data.preferences';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

const FQ_LEGADO_LOGIN_STORE_NAME: string = 'fq_legado_login';

/** 书源登录 Cookie 存储（静态，内存缓存 + preferences 落盘）。 */
export class FqLegadoLogin {
  private static pref: preferences.Preferences | null = null;
  /** sourceUrl → Cookie 串。 */
  private static cookies: Map<string, string> = new Map<string, string>();

  public static init(context: common.Context): void {
    try {
      FqLegadoLogin.pref = preferences.getPreferencesSync(context,
        { name: FQ_LEGADO_LOGIN_STORE_NAME });
      // preferences 无同步枚举 API：登录态按需读取（getSync 在首次访问时补内存缓存）
    } catch (error) {
      FqLegadoLogin.pref = null;
    }
  }

  /** 书源 Cookie（无登录态返回空串；首次访问按需读 preferences 并缓存）。 */
  public static cookieOf(sourceUrl: string): string {
    const key: string = sourceUrl.trim();
    if (key.length === 0) {
      return '';
    }
    const cached: string | undefined = FqLegadoLogin.cookies.get(key);
    if (cached !== undefined) {
      return cached;
    }
    const pref: preferences.Preferences | null = FqLegadoLogin.pref;
    if (pref === null) {
      return '';
    }
    try {
      const raw: preferences.ValueType = pref.getSync(key, '');
      const cookie: string = typeof raw === 'string' ? raw : '';
      FqLegadoLogin.cookies.set(key, cookie);
      return cookie;
    } catch (error) {
      return '';
    }
  }

  public static hasCookie(sourceUrl: string): boolean {
    return FqLegadoLogin.cookieOf(sourceUrl).length > 0;
  }

  /** 清空内存缓存（「清除所有数据」时配合 prefs 清空立即生效）。 */
  public static clearAllMemory(): void {
    FqLegadoLogin.cookies.clear();
  }

  /** 保存登录 Cookie（登录完成回调）。 */
  public static setCookie(sourceUrl: string, cookie: string): void {
    const key: string = sourceUrl.trim();
    if (key.length === 0) {
      return;
    }
    FqLegadoLogin.cookies.set(key, cookie);
    const pref: preferences.Preferences | null = FqLegadoLogin.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(key, cookie);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 退出登录（清空该书源 Cookie）。 */
  public static clearCookie(sourceUrl: string): void {
    const key: string = sourceUrl.trim();
    if (key.length === 0) {
      return;
    }
    FqLegadoLogin.cookies.delete(key);
    const pref: preferences.Preferences | null = FqLegadoLogin.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.deleteSync(key);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略删除失败
    }
  }
}
