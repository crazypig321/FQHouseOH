/**
 * 账号个性化推荐服务（纯 ArkTS 直连上游，零 Rust 修改）：
 * - 登录态仅在端侧内存读取：红果（FqHongguoSessionStore）与番茄网页（WebCookieManager），
 *   绝不写入日志、绝不回传、绝不进备份；
 * - 账号选择：默认番茄优先（'auto'）；双账号可经 FqAppSettingsStore.personalRecommendAccount
 *   显式指定 'fanqie' / 'hongguo'，显式选择登出时自动回落另一已登录账号；
 * - 账号安全策略（对齐 novel-sound account_library.rs）：同一本机固定持久化单个
 *   (device_id, install_id)，不轮换设备池，避免账号触发风控；
 * - 直接复用 FqParser.ets 的 fqParseHomepage / fqParseSeriesFeed，异常时调用方回退默认匿名链路；
 * - 红果账号下短剧页推荐（t16）走「随心看」推荐流（aid=8662 novelread bookmall，
 *   tab/v1 + cell/change/v1，无签名 + Cookie 直连，对齐 hongguoTV RecommendationFeed）。
 */

import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { webview } from '@kit.ArkWeb';
import preferences from '@ohos.data.preferences';
import { BusinessError } from '@kit.BasicServicesKit';
import { FqHongguoSavedSession, FqHongguoSessionStore } from './FqHongguoImport';
import { fqParseHomepage, fqParseSeriesFeed } from './FqParser';
import { fqAsArray, fqAsInt, fqAsRecord, fqBool, fqParseObject, fqStr } from './FqJson';
import { FqHomePage } from '../model/FqModels';
import { FqLog } from './FqLogStore';
import { appState } from '../entryability/AppState';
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

/** 读取持久化的推荐账号选择（白名单外值按 'auto' 番茄优先处理）。 */
function storedPrefSource(): string {
  const pref: string = appState.personalRecommendAccount;
  return pref === 'fanqie' || pref === 'hongguo' ? pref : 'auto';
}

/**
 * 解析当前可用账号：
 * - prefSource 为空（默认）：使用持久化推荐账号选择（storedPrefSource）；
 * - 'auto'：番茄优先；
 * - 显式 'hongguo' / 'fanqie'：优先该账号，登出时回落另一已登录账号。
 */
function resolveAccount(context: common.Context, prefSource: string = ''): FqResolvedAccount {
  const source: string = prefSource.length > 0 ? prefSource : storedPrefSource();
  const hg: string = readHongguoCookie(context);
  const fq: string = readFanqieWebCookie();
  if (source === 'hongguo') {
    if (hg.length > 0) {
      return new FqResolvedAccount('hongguo', '红果账号', hg);
    }
    if (fq.length > 0) {
      return new FqResolvedAccount('fanqie', '番茄账号', fq);
    }
    return new FqResolvedAccount('none', '未登录', '');
  }
  if (source === 'fanqie') {
    if (fq.length > 0) {
      return new FqResolvedAccount('fanqie', '番茄账号', fq);
    }
    if (hg.length > 0) {
      return new FqResolvedAccount('hongguo', '红果账号', hg);
    }
    return new FqResolvedAccount('none', '未登录', '');
  }
  // 'auto'：番茄优先。
  if (fq.length > 0) {
    return new FqResolvedAccount('fanqie', '番茄账号', fq);
  }
  if (hg.length > 0) {
    return new FqResolvedAccount('hongguo', '红果账号', hg);
  }
  return new FqResolvedAccount('none', '未登录', '');
}

/** 查询当前本机账号登录状态（供 UI 展示，不含任何 Cookie）。 */
export function fqGetAccountRecommendStatus(context: common.Context,
  prefSource: string = ''): FqAccountRecommendStatus {
  const hg: boolean = readHongguoCookie(context).length > 0;
  const fq: boolean = readFanqieWebCookie().length > 0;
  const active: FqResolvedAccount = resolveAccount(context, prefSource);
  return new FqAccountRecommendStatus(hg, fq, active.source, active.label);
}

/** 当前是否存在可用账号登录态。 */
export function fqHasAccountRecommendCookie(context: common.Context,
  prefSource: string = ''): boolean {
  return resolveAccount(context, prefSource).cookie.length > 0;
}

/**
 * 当前账号个性化推荐生效模式：
 * - 'off'：个性化开关关闭；
 * - 'none'：开关开但无任何账号登录态；
 * - 'fanqie' / 'hongguo'：当前生效账号源（含显式选择登出后的回落结果）。
 */
export function fqPersonalRecommendMode(context: common.Context): string {
  if (!appState.personalRecommend) {
    return 'off';
  }
  const account: FqResolvedAccount = resolveAccount(context, '');
  return account.cookie.length > 0 ? account.source : 'none';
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

/** 带账号 Cookie 直连上游拉取首页推荐（第一段；prefSource 默认用持久化推荐账号选择）。 */
export async function fqFetchPersonalHomepage(context: common.Context, tabType: number,
  offset: number, sessionId: string, prefSource: string = ''): Promise<FqHomePage | null> {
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
  prefSource: string = ''): Promise<FqHomePage | null> {
  const account: FqResolvedAccount = resolveAccount(context, prefSource);
  if (account.cookie.length === 0) {
    return null;
  }
  const dev: FqPinnedDevice = await getOrCreatePinnedDevice(context);
  return await fetchCellRaw(dev, tabType, cellId, offset, sessionId, account.cookie);
}

// ---------------------------------------------------------------------------
// 红果「随心看」推荐流（短剧页推荐 t16 红果账号下启用；对齐 hongguoTV
// RecommendationFeed：aid=8662 novelread bookmall tab16，无签名 + Cookie 直连，
// 首段 tab/v1 开 cell，续刷 cell/change/v1；登录后不带 device_id/iid）。
// ---------------------------------------------------------------------------

/** 随心看单列续刷上下文（首段发现，第二段携带）。 */
class FqHongguoFeedFlow {
  readonly cellId: string;
  readonly planId: string;
  readonly versionTag: string;

  constructor(cellId: string, planId: string, versionTag: string) {
    this.cellId = cellId;
    this.planId = planId;
    this.versionTag = versionTag;
  }
}

/** 随心看可用同族域名（110 一类校验/限流错误换路重试）。 */
const FQ_HG_FEED_HOSTS: string[] = [
  'https://api5-normal-sinfonlinea.fqnovel.com',
  'https://api5-normal-hl.fqnovel.com',
  'https://api5-normal-lf.fqnovel.com',
];
const FQ_HG_FEED_UA: string = 'com.dragon.read/73532 (Linux; U; Android 16; zh_CN; 25053RT47C)';
/** 首段发现的单列续刷上下文（模块级；第二段按 cellId 匹配取用，不匹配返回 null 防误用）。 */
let hongguoFeedFlow: FqHongguoFeedFlow | null = null;

/** 纯数字 ID 校验（[1-9][0-9]{0,29}，对齐 hongguoTV cellFlow 校验）。 */
function fqIsFeedNumericId(id: string): boolean {
  if (id.length === 0 || id.length > 30 || id.charAt(0) === '0') {
    return false;
  }
  for (let i: number = 0; i < id.length; i++) {
    const ch: string = id.charAt(i);
    if (ch < '0' || ch > '9') {
      return false;
    }
  }
  return true;
}

function fqIsFeedSafeText(text: string): boolean {
  if (text.length > 4096) {
    return false;
  }
  return text.indexOf('\r') < 0 && text.indexOf('\n') < 0 && text.indexOf('\0') < 0;
}

/** 从 tab/v1 首段响应提取单列续刷上下文（bottom_unlimited && client_template==7）。 */
function extractHongguoFeedFlow(payload: Record<string, Object>): FqHongguoFeedFlow | null {
  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (data === null) {
    return null;
  }
  const tabItems: Object[] | null = fqAsArray(data['tab_item']);
  if (tabItems === null) {
    return null;
  }
  for (const rawTab of tabItems) {
    const tab: Record<string, Object> | null = fqAsRecord(rawTab);
    if (tab === null || fqStr(tab, 'tab_type') !== '16') {
      continue;
    }
    if (!fqBool(tab, 'bottom_unlimited') || fqAsInt(tab['client_template'], -1) !== 7) {
      continue;
    }
    const cells: Object[] | null = fqAsArray(tab['cell_data']);
    const cell: Record<string, Object> | null =
      cells !== null && cells.length > 0 ? fqAsRecord(cells[0]) : null;
    if (cell === null) {
      continue;
    }
    let cellId: string = fqStr(cell, 'cell_id_str');
    if (cellId.length === 0) {
      cellId = fqStr(cell, 'cell_id');
    }
    const planId: string = fqStr(tab, 'bookstore_id');
    const versionTag: string = fqStr(tab, 'version_tag');
    if (fqIsFeedNumericId(cellId) && fqIsFeedNumericId(planId) && fqIsFeedSafeText(versionTag)) {
      return new FqHongguoFeedFlow(cellId, planId, versionTag);
    }
  }
  return null;
}

/** 随心看基础参数（不带 device_id/iid：登录 Cookie + 固定设备号会被上游拒 110）。 */
function hongguoFeedPairs(offset: number, sessionId: string, clientReqType: string): FqQueryPair[] {
  const pairs: FqQueryPair[] = [
    new FqQueryPair('aid', '8662'),
    new FqQueryPair('app_name', 'novelread'),
    new FqQueryPair('channel', 'update_64'),
    new FqQueryPair('device_platform', 'android'),
    new FqQueryPair('os', 'android'),
    new FqQueryPair('ssmix', 'a'),
    new FqQueryPair('device_type', '25053RT47C'),
    new FqQueryPair('device_brand', 'Redmi'),
    new FqQueryPair('language', 'zh'),
    new FqQueryPair('os_api', '36'),
    new FqQueryPair('os_version', '16'),
    new FqQueryPair('resolution', '1280*2772'),
    new FqQueryPair('dpi', '520'),
    new FqQueryPair('ac', 'wifi'),
    new FqQueryPair('version_code', '73532'),
    new FqQueryPair('version_name', '7.3.5.32'),
    new FqQueryPair('manifest_version_code', '73532'),
    new FqQueryPair('update_version_code', '73532'),
    new FqQueryPair('tab_type', '16'),
    new FqQueryPair('bottom_tab_type', '7'),
    new FqQueryPair('landing_bottom_tab_type', '7'),
    new FqQueryPair('offset', `${offset}`),
    new FqQueryPair('client_req_type', clientReqType),
    new FqQueryPair('_rticket', `${Date.now()}`),
  ];
  if (sessionId.length > 0) {
    pairs.push(new FqQueryPair('session_id', sessionId));
  }
  return pairs;
}

/** 随心看请求（三域名轮换重试；无签名，Cookie + 固定头直连）。 */
async function requestHongguoFeedJson(path: string, query: string,
  cookie: string): Promise<Record<string, Object>> {
  let lastMessage: string = '';
  for (let attempt: number = 0; attempt < FQ_HG_FEED_HOSTS.length; attempt++) {
    const client: http.HttpRequest = http.createHttp();
    try {
      const res: http.HttpResponse = await client.request(
        `${FQ_HG_FEED_HOSTS[attempt]}${path}?${query}`,
        {
          method: http.RequestMethod.GET,
          header: {
            'User-Agent': FQ_HG_FEED_UA,
            'Accept': 'application/json',
            'X-XS-From-Web': '0',
            'Sdk-Version': '2',
            'Cookie': cookie,
          },
          expectDataType: http.HttpDataType.STRING,
          connectTimeout: 8000,
          readTimeout: 12000,
        },
      );
      if (res.responseCode !== 200 || typeof res.result !== 'string' || res.result.length === 0) {
        lastMessage = `HTTP ${res.responseCode}`;
        continue;
      }
      const parsed: Record<string, Object> | null = fqParseObject(res.result);
      if (parsed !== null) {
        return parsed;
      }
      lastMessage = '响应非 JSON 对象';
    } catch (error) {
      lastMessage = `${error}`;
    } finally {
      client.destroy();
    }
  }
  throw new Error(lastMessage.length > 0 ? `随心看请求失败（${lastMessage}）` : '随心看请求失败');
}

/** 红果账号「随心看」首段（tab/v1）：开 cell + 首批卡片；无红果登录态返回 null。 */
export async function fqFetchHongguoFeedHomepage(context: common.Context,
  offset: number, sessionId: string): Promise<FqHomePage | null> {
  const cookie: string = readHongguoCookie(context);
  if (cookie.length === 0) {
    return null;
  }
  const pairs: FqQueryPair[] =
    hongguoFeedPairs(offset, sessionId, offset === 0 ? '1' : '2');
  const payload: Record<string, Object> = await requestHongguoFeedJson(
    '/reading/bookapi/bookmall/tab/v1/', fqSortedQuery(pairs), cookie);
  const code: number = fqAsInt(payload['code'], -1);
  if (code !== 0) {
    throw new Error(`随心看错误码 ${code}`);
  }
  const flow: FqHongguoFeedFlow | null = extractHongguoFeedFlow(payload);
  const page: FqHomePage = fqParseHomepage(payload, 16);
  // cellId 对齐 flow：发现单列续刷上下文时缓存并回传其 cellId 引导第二段；
  // 未发现时回空串防止调用方误入第二段。
  const cellId: string = flow !== null ? flow.cellId : '';
  if (flow !== null) {
    hongguoFeedFlow = flow;
  }
  return new FqHomePage(page.items, page.nextOffset, page.sessionId, cellId);
}

/** 红果账号「随心看」续刷（cell/change/v1）：按首段缓存的 flow 续页；
 *  flow 缺失或 cellId 不匹配返回 null（调用方回退匿名流）。 */
export async function fqFetchHongguoFeedSeriesFeed(context: common.Context, cellId: string,
  offset: number, sessionId: string): Promise<FqHomePage | null> {
  const cookie: string = readHongguoCookie(context);
  if (cookie.length === 0) {
    return null;
  }
  const flow: FqHongguoFeedFlow | null = hongguoFeedFlow;
  if (flow === null || flow.cellId !== cellId) {
    return null;
  }
  const pairs: FqQueryPair[] = hongguoFeedPairs(offset, sessionId, '2');
  pairs.push(new FqQueryPair('cell_id', flow.cellId));
  pairs.push(new FqQueryPair('plan_id', flow.planId));
  pairs.push(new FqQueryPair('version_tag', flow.versionTag));
  pairs.push(new FqQueryPair('client_template', '7'));
  pairs.push(new FqQueryPair('change_type', '0'));
  const payload: Record<string, Object> = await requestHongguoFeedJson(
    '/reading/bookapi/bookmall/cell/change/v1/', fqSortedQuery(pairs), cookie);
  const code: number = fqAsInt(payload['code'], -1);
  if (code !== 0) {
    throw new Error(`随心看续刷错误码 ${code}`);
  }
  return fqParseSeriesFeed(payload);
}
