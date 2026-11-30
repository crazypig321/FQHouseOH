/**
 * 账号个性化推荐服务（纯 ArkTS 直连上游，零 Rust 修改）：
 * - 登录态仅在端侧内存读取：优先红果（FqHongguoSessionStore），其次番茄网页（WebCookieManager），
 *   绝不写入日志、绝不回传、绝不进备份；
 * - 账号安全策略（对齐 novel-sound account_library.rs）：同一本机固定持久化单个
 *   (device_id, install_id)，不轮换设备池，避免账号触发风控；
 * - 直接复用 FqParser.ets 的 fqParseHomepage / fqParseSeriesFeed，异常时调用方回退默认匿名链路。
 */

import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { webview } from '@kit.ArkWeb';
import preferences from '@ohos.data.preferences';
import { BusinessError } from '@kit.BasicServicesKit';
import { FqHongguoSavedSession, FqHongguoSessionStore } from './FqHongguoImport';
import { fqParseHomepage, fqParseSeriesFeed } from './FqParser';
import { fqParseObject, fqStr } from './FqJson';
import { FqHomePage } from '../model/FqModels';
import { FqLog } from './FqLogStore';
import {
  FQ_FANQIE_AID,
  FQ_FANQIE_UA,
  FqQueryPair,
  fqMd5HexUpper,
  fqRandomDigits,
  fqSignUpstreamHeaders,
  fqSortedQuery,
  fqUtf8Bytes,
} from './FqUpstreamSigner';

const FQ_UPSTREAM_HOST_B: string = 'https://api5-normal-sinfonlineb.fqnovel.com';
const FQ_DEV_PREF_NAME: string = 'fq_personal_rec_dev';
const FQ_DEV_KEY_DID: string = 'pinned_device_id';
const FQ_DEV_KEY_IID: string = 'pinned_install_id';
const FQ_DEV_KEY_REGISTERED: string = 'pinned_registered';

export class FqAccountRecommendStatus {
  readonly hongguoLoggedIn: boolean;
  readonly fanqieLoggedIn: boolean;
  /** 当前生效账号源：'hongguo' | 'fanqie' | 'none'。 */
  readonly activeSource: string;
  readonly activeLabel: string;

  constructor(hongguoLoggedIn: boolean, fanqieLoggedIn: boolean,
    activeSource: string, activeLabel: string) {
    this.hongguoLoggedIn = hongguoLoggedIn;
    this.fanqieLoggedIn = fanqieLoggedIn;
    this.activeSource = activeSource;
    this.activeLabel = activeLabel;
  }
}

export class FqPinnedDevice {
  readonly deviceId: string;
  readonly installId: string;

  constructor(deviceId: string, installId: string) {
    this.deviceId = deviceId;
    this.installId = installId;
  }
}

class FqResolvedAccount {
  readonly source: string;
  readonly label: string;
  readonly cookie: string;

  constructor(source: string, label: string, cookie: string) {
    this.source = source;
    this.label = label;
    this.cookie = cookie;
  }
}

let cachedDevice: FqPinnedDevice | null = null;
let registerAttempted: boolean = false;

/** 读取番茄网页登录 Cookie（仅内存判定会话标识，不落日志）。 */
function readFanqieWebCookie(): string {
  try {
    const cookies: string = webview.WebCookieManager.fetchCookieSync('https://fanqienovel.com/');
    if (typeof cookies !== 'string' || cookies.length === 0) {
      return '';
    }
    const parts: string[] = cookies.split(';');
    for (const part of parts) {
      const entry: string = part.trim();
      const eq: number = entry.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const key: string = entry.substring(0, eq);
      if (key === 'sessionid' || key === 'sessionid_ss' || key === 'sid_tt') {
        return cookies;
      }
    }
  } catch (_err) {
    // WebView 尚未初始化时静默忽略
  }
  return '';
}

/** 读取红果本机持久化登录态 Cookie（仅内存持有，不落日志）。 */
function readHongguoCookie(context: common.Context): string {
  try {
    const saved: FqHongguoSavedSession | null = FqHongguoSessionStore.load(context);
    return saved !== null ? saved.cookie : '';
  } catch (_err) {
    return '';
  }
}

/** 解析当前可用账号（默认优先红果，其次番茄；可指定 'hongguo' / 'fanqie'）。 */
function resolveAccount(context: common.Context, prefSource: string = 'auto'): FqResolvedAccount {
  const hg: string = readHongguoCookie(context);
  const fq: string = readFanqieWebCookie();
  if (prefSource === 'hongguo') {
    return hg.length > 0
      ? new FqResolvedAccount('hongguo', '红果账号', hg)
      : new FqResolvedAccount('none', '未登录', '');
  }
  if (prefSource === 'fanqie') {
    return fq.length > 0
      ? new FqResolvedAccount('fanqie', '番茄账号', fq)
      : new FqResolvedAccount('none', '未登录', '');
  }
  if (hg.length > 0) {
    return new FqResolvedAccount('hongguo', '红果账号', hg);
  }
  if (fq.length > 0) {
    return new FqResolvedAccount('fanqie', '番茄账号', fq);
  }
  return new FqResolvedAccount('none', '未登录', '');
}

/** 查询当前本机账号登录状态（供 UI 展示，不含任何 Cookie）。 */
export function fqGetAccountRecommendStatus(context: common.Context,
  prefSource: string = 'auto'): FqAccountRecommendStatus {
  const hg: boolean = readHongguoCookie(context).length > 0;
  const fq: boolean = readFanqieWebCookie().length > 0;
  const active: FqResolvedAccount = resolveAccount(context, prefSource);
  return new FqAccountRecommendStatus(hg, fq, active.source, active.label);
}

/** 当前是否存在可用账号登录态。 */
export function fqHasAccountRecommendCookie(context: common.Context,
  prefSource: string = 'auto'): boolean {
  return resolveAccount(context, prefSource).cookie.length > 0;
}

/** 获取本机固定绑定的 (device_id, install_id)，优先使用一次官方 device_register 下发的真实标识。 */
async function getOrCreatePinnedDevice(context: common.Context): Promise<FqPinnedDevice> {
  if (cachedDevice !== null) {
    return cachedDevice;
  }
  let pref: preferences.Preferences | null = null;
  let savedDid: string = '';
  let savedIid: string = '';
  let registered: boolean = false;
  try {
    pref = preferences.getPreferencesSync(context, { name: FQ_DEV_PREF_NAME });
    const rawDid: preferences.ValueType = pref.getSync(FQ_DEV_KEY_DID, '');
    const rawIid: preferences.ValueType = pref.getSync(FQ_DEV_KEY_IID, '');
    const rawReg: preferences.ValueType = pref.getSync(FQ_DEV_KEY_REGISTERED, false);
    if (typeof rawDid === 'string') {
      savedDid = rawDid;
    }
    if (typeof rawIid === 'string') {
      savedIid = rawIid;
    }
    if (typeof rawReg === 'boolean') {
      registered = rawReg;
    }
  } catch (_err) {
    pref = null;
  }

  if (savedDid.length >= 10 && savedIid.length >= 10 && (registered || registerAttempted)) {
    cachedDevice = new FqPinnedDevice(savedDid, savedIid);
    return cachedDevice;
  }

  if (!registered && !registerAttempted) {
    registerAttempted = true;
    const reg: FqPinnedDevice | null = await tryRegisterDevice();
    if (reg !== null) {
      savedDid = reg.deviceId;
      savedIid = reg.installId;
      registered = true;
      savePinnedDevice(pref, savedDid, savedIid, true);
      cachedDevice = reg;
      return reg;
    }
  }

  if (savedDid.length < 10 || savedIid.length < 10) {
    savedDid = `74${fqRandomDigits(17)}`;
    savedIid = `74${fqRandomDigits(17)}`;
    savePinnedDevice(pref, savedDid, savedIid, false);
  }
  cachedDevice = new FqPinnedDevice(savedDid, savedIid);
  return cachedDevice;
}

function savePinnedDevice(pref: preferences.Preferences | null,
  did: string, iid: string, registered: boolean): void {
  if (pref === null) {
    return;
  }
  try {
    pref.putSync(FQ_DEV_KEY_DID, did);
    pref.putSync(FQ_DEV_KEY_IID, iid);
    pref.putSync(FQ_DEV_KEY_REGISTERED, registered);
    pref.flush().catch((_e: BusinessError): void => {});
  } catch (_err) {
    // 落盘失败忽略
  }
}

async function tryRegisterDevice(): Promise<FqPinnedDevice | null> {
  const nowMs: number = Date.now();
  const q: string = fqSortedQuery([
    new FqQueryPair('aid', `${FQ_FANQIE_AID}`),
    new FqQueryPair('app_name', 'novelapp'),
    new FqQueryPair('channel', 'xiaomi_1967_64'),
    new FqQueryPair('device_platform', 'android'),
    new FqQueryPair('os', 'android'),
    new FqQueryPair('os_api', '36'),
    new FqQueryPair('os_version', '16'),
    new FqQueryPair('device_type', '25053RT47C'),
    new FqQueryPair('device_brand', 'Redmi'),
    new FqQueryPair('resolution', '1280*2620'),
    new FqQueryPair('dpi', '520'),
    new FqQueryPair('version_code', '72432'),
    new FqQueryPair('version_name', '7.2.4.32'),
    new FqQueryPair('manifest_version_code', '72432'),
    new FqQueryPair('update_version_code', '72432'),
    new FqQueryPair('ac', 'wifi'),
    new FqQueryPair('language', 'zh'),
    new FqQueryPair('ssmix', 'a'),
    new FqQueryPair('host_abi', 'arm64-v8a'),
    new FqQueryPair('ts', `${Math.floor(nowMs / 1000)}`),
    new FqQueryPair('_rticket', `${nowMs}`),
  ]);
  const openudid: string = fqRandomDigits(16);
  const headerObj: Record<string, Object> = {};
  headerObj['display_name'] = '番茄小说';
  headerObj['update_version_code'] = '72432';
  headerObj['manifest_version_code'] = '72432';
  headerObj['aid'] = FQ_FANQIE_AID;
  headerObj['channel'] = 'xiaomi_1967_64';
  headerObj['package'] = 'com.dragon.read';
  headerObj['app_version'] = '7.2.4.32';
  headerObj['version_code'] = '72432';
  headerObj['sdk_version'] = 'v04.04.05-ov-android';
  headerObj['sdk_target_version'] = 29;
  headerObj['os'] = 'Android';
  headerObj['os_version'] = '16';
  headerObj['os_api'] = '36';
  headerObj['device_model'] = '25053RT47C';
  headerObj['device_brand'] = 'Redmi';
  headerObj['device_manufacturer'] = 'Xiaomi';
  headerObj['device_category'] = 'phone';
  headerObj['cpu_abi'] = 'arm64-v8a';
  headerObj['density_dpi'] = '520';
  headerObj['display_density'] = 'mdpi';
  headerObj['resolution'] = '1280x2620';
  headerObj['language'] = 'zh';
  headerObj['timezone'] = 8;
  headerObj['access'] = 'wifi';
  headerObj['not_request_sender'] = 0;
  headerObj['carrier'] = 'CHINA MOBILE';
  headerObj['mcc_mnc'] = '46007';
  headerObj['openudid'] = openudid;
  headerObj['region'] = 'CN';
  headerObj['tz_name'] = 'Asia/Shanghai';
  headerObj['tz_offset'] = 28800;
  headerObj['sim_region'] = 'cn';

  const bodyObj: Record<string, Object> = {};
  bodyObj['magic_tag'] = 'ss_app_log';
  bodyObj['header'] = headerObj;
  bodyObj['_gen_time'] = nowMs;

  const client: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await client.request(
      `https://log5-applog-lq.fqnovel.com/service/2/device_register/?${q}`,
      {
        method: http.RequestMethod.POST,
        header: {
          'Content-Type': 'application/json; charset=utf-8',
          'User-Agent': FQ_FANQIE_UA,
        },
        extraData: JSON.stringify(bodyObj),
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 5000,
        readTimeout: 6000,
      },
    );
    if (res.responseCode === 200 && typeof res.result === 'string') {
      const rec: Record<string, Object> | null = fqParseObject(res.result);
      if (rec !== null) {
        const did: string = fqStr(rec, 'device_id_str') || fqStr(rec, 'device_id');
        const iid: string = fqStr(rec, 'install_id_str') || fqStr(rec, 'install_id');
        if (did.length >= 10 && did !== '0' && iid.length >= 10 && iid !== '0') {
          FqLog.i('personal', '账号推荐设备标识注册成功');
          return new FqPinnedDevice(did, iid);
        }
      }
    }
  } catch (_err) {
    // 注册失败回退本地固定随机标识
  } finally {
    client.destroy();
  }
  return null;
}

function baseBookmallPairs(dev: FqPinnedDevice, tabType: number, offset: number,
  sessionId: string): FqQueryPair[] {
  const pairs: FqQueryPair[] = [
    new FqQueryPair('iid', dev.installId),
    new FqQueryPair('device_id', dev.deviceId),
    new FqQueryPair('ac', 'wifi'),
    new FqQueryPair('channel', 'xiaomi_1967_64'),
    new FqQueryPair('aid', `${FQ_FANQIE_AID}`),
    new FqQueryPair('app_name', 'novelapp'),
    new FqQueryPair('version_code', '72432'),
    new FqQueryPair('version_name', '7.2.4.32'),
    new FqQueryPair('device_platform', 'android'),
    new FqQueryPair('os', 'android'),
    new FqQueryPair('ssmix', 'a'),
    new FqQueryPair('device_type', '25053RT47C'),
    new FqQueryPair('device_brand', 'Redmi'),
    new FqQueryPair('language', 'zh'),
    new FqQueryPair('os_api', '36'),
    new FqQueryPair('os_version', '16'),
    new FqQueryPair('manifest_version_code', '72432'),
    new FqQueryPair('resolution', '1280*2620'),
    new FqQueryPair('dpi', '520'),
    new FqQueryPair('update_version_code', '72432'),
    new FqQueryPair('host_abi', 'arm64-v8a'),
    new FqQueryPair('dragon_device_type', 'phone'),
    new FqQueryPair('pv_player', '72432'),
    new FqQueryPair('compliance_status', '0'),
    new FqQueryPair('need_personal_recommend', '1'),
    new FqQueryPair('player_so_load', '1'),
    new FqQueryPair('is_android_pad_screen', '0'),
    new FqQueryPair('rom_version', 'miui_V816_OS3.0.9.0.WOLCNXM'),
    new FqQueryPair('tab_type', `${tabType}`),
    new FqQueryPair('offset', `${offset}`),
    new FqQueryPair('tab_index', '0'),
    new FqQueryPair('last_tab_index', '0'),
    new FqQueryPair('classic_tab_style', 'v3'),
    new FqQueryPair('lore_tab_style', 'v5'),
    new FqQueryPair('req_rank_algo', '101'),
    new FqQueryPair('screen_width_px', '1281'),
    new FqQueryPair('video_type_preferences_str', '[]'),
  ];
  if (sessionId.length > 0) {
    pairs.push(new FqQueryPair('session_id', sessionId));
  }
  return pairs;
}

async function requestSignedJson(url: string, query: string, cookie: string,
  method: http.RequestMethod = http.RequestMethod.GET,
  bodyText: string = ''): Promise<Record<string, Object>> {
  let stubHex: string = '';
  if (bodyText.length > 0) {
    stubHex = fqMd5HexUpper(fqUtf8Bytes(bodyText));
  }
  const headers: Record<string, string> = fqSignUpstreamHeaders(query, cookie, stubHex);
  if (bodyText.length > 0) {
    headers['Content-Type'] = 'application/json; charset=utf-8';
  }
  const options: http.HttpRequestOptions = {
    method,
    header: headers,
    expectDataType: http.HttpDataType.STRING,
    connectTimeout: 8000,
    readTimeout: 12000,
  };
  if (bodyText.length > 0) {
    options.extraData = bodyText;
  }
  const client: http.HttpRequest = http.createHttp();
  try {
    const res: http.HttpResponse = await client.request(`${url}?${query}`, options);
    if (res.responseCode !== 200 || typeof res.result !== 'string' || res.result.length === 0) {
      throw new Error(`HTTP ${res.responseCode}`);
    }
    const parsed: Record<string, Object> | null = fqParseObject(res.result);
    if (parsed === null) {
      throw new Error('响应非 JSON 对象');
    }
    return parsed;
  } finally {
    client.destroy();
  }
}

async function fetchTabRaw(dev: FqPinnedDevice, tabType: number, offset: number,
  sessionId: string, cookie: string): Promise<FqHomePage> {
  const pairs: FqQueryPair[] = baseBookmallPairs(dev, tabType, offset, sessionId);
  pairs.push(new FqQueryPair('client_template', '0'));
  pairs.push(new FqQueryPair('client_req_type', '1'));
  const query: string = fqSortedQuery(pairs);
  const payload: Record<string, Object> = await requestSignedJson(
    `${FQ_UPSTREAM_HOST_B}/reading/bookapi/bookmall/tab/v`, query, cookie,
  );
  return fqParseHomepage(payload, tabType);
}

async function fetchCellRaw(dev: FqPinnedDevice, tabType: number, cellId: string,
  offset: number, sessionId: string, cookie: string): Promise<FqHomePage> {
  const pairs: FqQueryPair[] = baseBookmallPairs(dev, tabType, offset, sessionId);
  pairs.push(new FqQueryPair('cell_id', cellId));
  pairs.push(new FqQueryPair('client_template', '2'));
  pairs.push(new FqQueryPair('client_req_type', '2'));
  pairs.push(new FqQueryPair('unlimited_selector_change_type', '2'));
  const query: string = fqSortedQuery(pairs);
  const payload: Record<string, Object> = await requestSignedJson(
    `${FQ_UPSTREAM_HOST_B}/reading/bookapi/bookmall/cell/change/v`, query, cookie,
  );
  return fqParseSeriesFeed(payload);
}

/** 带账号 Cookie 直连上游拉取首页推荐（第一段）。 */
export async function fqFetchPersonalHomepage(context: common.Context, tabType: number,
  offset: number, sessionId: string, prefSource: string = 'auto'): Promise<FqHomePage | null> {
  const account: FqResolvedAccount = resolveAccount(context, prefSource);
  if (account.cookie.length === 0) {
    return null;
  }
  const dev: FqPinnedDevice = await getOrCreatePinnedDevice(context);
  return await fetchTabRaw(dev, tabType, offset, sessionId, account.cookie);
}

/** 带账号 Cookie 直连上游拉取系列推荐流分页（第二段 cell/change）。 */
export async function fqFetchPersonalSeriesFeed(context: common.Context, tabType: number,
  cellId: string, offset: number, sessionId: string,
  prefSource: string = 'auto'): Promise<FqHomePage | null> {
  const account: FqResolvedAccount = resolveAccount(context, prefSource);
  if (account.cookie.length === 0) {
    return null;
  }
  const dev: FqPinnedDevice = await getOrCreatePinnedDevice(context);
  return await fetchCellRaw(dev, tabType, cellId, offset, sessionId, account.cookie);
}
