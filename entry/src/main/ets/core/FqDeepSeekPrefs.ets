/**
 * DeepSeek 网页反代配置持久化（DeepSeek 反向代理页）：
 * preferences 独立存储（fq_deepseek_proxy）：
 * - port：本地 HTTP 服务端口（默认 8765）；
 * - password：OpenAI 兼容接口的访问密码（API Key，需为可见 ASCII 无空格）。
 * 已接入备份恢复（FqLibraryBackup）与「清除所有数据」（FqDataCleaner）。
 */

import preferences from '@ohos.data.preferences';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

const FQ_DEEPSEEK_STORE_NAME: string = 'fq_deepseek_proxy';
const FQ_DEEPSEEK_KEY_PORT: string = 'port';
const FQ_DEEPSEEK_KEY_PASSWORD: string = 'password';
export const FQ_DEEPSEEK_DEFAULT_PORT: number = 6656;
export const FQ_DEEPSEEK_PORT_MIN: number = 1;
export const FQ_DEEPSEEK_PORT_MAX: number = 65535;
export const FQ_DEEPSEEK_PASSWORD_MAX: number = 64;

export class FqDeepSeekPrefs {
  private static pref: preferences.Preferences | null = null;
  private static port: number = FQ_DEEPSEEK_DEFAULT_PORT;
  private static password: string = '';

  public static init(context: common.Context): void {
    if (FqDeepSeekPrefs.pref !== null) {
      return;
    }
    try {
      FqDeepSeekPrefs.pref =
        preferences.getPreferencesSync(context, { name: FQ_DEEPSEEK_STORE_NAME });
    } catch (error) {
      FqDeepSeekPrefs.pref = null;
      return;
    }
    const pref: preferences.Preferences = FqDeepSeekPrefs.pref;
    try {
      const rawPort: preferences.ValueType = pref.getSync(FQ_DEEPSEEK_KEY_PORT, FQ_DEEPSEEK_DEFAULT_PORT);
      if (typeof rawPort === 'number' && Number.isFinite(rawPort)) {
        let port: number = Math.trunc(rawPort);
        if (port === 8765) {
          // 旧默认端口 8765 迁移到新默认 6656
          port = FQ_DEEPSEEK_DEFAULT_PORT;
          try {
            pref.putSync(FQ_DEEPSEEK_KEY_PORT, port);
            pref.flush().catch((_error: BusinessError): void => {
            });
          } catch (error) {
            // 迁移写入失败仍使用新默认值
          }
        }
        if (port >= FQ_DEEPSEEK_PORT_MIN && port <= FQ_DEEPSEEK_PORT_MAX) {
          FqDeepSeekPrefs.port = port;
        }
      }
      const rawPassword: preferences.ValueType = pref.getSync(FQ_DEEPSEEK_KEY_PASSWORD, '');
      if (typeof rawPassword === 'string') {
        const password: string = FqDeepSeekPrefs.clampPassword(rawPassword);
        FqDeepSeekPrefs.password = password;
      }
    } catch (error) {
      // 损坏数据按默认值处理
    }
  }

  /** 密码钳制：去首尾空白、截断到上限、仅保留可见 ASCII 无空格字符（非法返回 ''）。 */
  public static clampPassword(raw: string): string {
    const trimmed: string = raw.trim();
    if (trimmed.length === 0) {
      return '';
    }
    if (trimmed.length > FQ_DEEPSEEK_PASSWORD_MAX) {
      return '';
    }
    return /^[\x21-\x7e]+$/.test(trimmed) ? trimmed : '';
  }

  private static persist(key: string, value: preferences.ValueType): void {
    const pref: preferences.Preferences | null = FqDeepSeekPrefs.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(key, value);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  public static getPort(): number {
    return FqDeepSeekPrefs.port;
  }

  public static setPort(port: number): void {
    const safe: number = Math.trunc(port);
    if (safe < FQ_DEEPSEEK_PORT_MIN || safe > FQ_DEEPSEEK_PORT_MAX) {
      return;
    }
    FqDeepSeekPrefs.port = safe;
    FqDeepSeekPrefs.persist(FQ_DEEPSEEK_KEY_PORT, safe);
  }

  public static getPassword(): string {
    return FqDeepSeekPrefs.password;
  }

  public static setPassword(password: string): void {
    FqDeepSeekPrefs.password = FqDeepSeekPrefs.clampPassword(password);
    FqDeepSeekPrefs.persist(FQ_DEEPSEEK_KEY_PASSWORD, FqDeepSeekPrefs.password);
  }
}
