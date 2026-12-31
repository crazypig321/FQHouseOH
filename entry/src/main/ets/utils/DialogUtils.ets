/**
 * 公共弹窗管理（参考 musicfreeOH DialogManager，适配本项目）：
 * 宿主页（持有 CustomDialogController）aboutToAppear 时经 Register 注册
 * 打开/轻提示/关闭动作，aboutToDisappear 时经 Unregister 注销；
 * 各处经 OpenDialog(key) 打开弹窗，宿主内容构建按 dialogChangeKey 分发内容组件；
 * 弹窗消失时宿主 onWillDisappear 调 DisappearDialog 清理状态并触发一次性关闭回调。
 */

import { ButtonOptions } from '@kit.ArkUI';
import { fileIo } from '@kit.CoreFileKit';
import { appState } from '../entryability/AppState';
import { FqWebDavBackupEntry } from '../core/FqWebDav';
import { FqCustomReaderTheme, FqThemeDialogueConfig } from '../core/FqReaderStore';
import { FqLegadoExploreKind } from '../model/FqLegadoModels';
import { FqLegadoSourceEntry } from '../core/FqLegadoSources';

/** 公共弹窗管理器：弹窗标识/宿主动作/生命周期回调的静态集散地。 */
/** 「选择书源」弹窗里的固定「聚合搜索」项标识（发现页选中它时搜索走全部书源聚合）。 */
export const FQ_EXPLORE_AGGREGATE_SOURCE: string = '@legado-aggregate-search';

/** 自定义颜色弹窗确认结果（色值 + 名称）。

 *  名称模式未开启时 name 恒为空串。 */
export class FqCustomColorResult {
  hex: string = '';
  name: string = '';

  constructor(hex: string = '', name: string = '') {
    this.hex = hex;
    this.name = name;
  }
}

export class DialogManager {
  /** 当前弹窗标识（如「通用确认」；空串表示当前无弹窗）。 */
  public static dialogChangeKey: string = '';

  /** 弹窗关闭回调（一次性，触发后自动清空）。 */
  public static onDialogClosed: (() => void) | null = null;

  // ===== 通用确认弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 通用确认弹窗标题。 */
  public static confirmTitle: string = '';
  /** 通用确认弹窗正文。 */
  public static confirmMessage: string = '';
  /** 通用确认弹窗确认按钮文案（移出/删除/清空等）。 */
  public static confirmLabel: string = '确定';
  /** 通用确认弹窗确认回调（点击确认后执行；取消/关闭弹窗不触发）。 */
  public static confirmCallback: (() => void) | null = null;
  /** 通用确认弹窗取消按钮文案（默认「取消」，ShowConfirm 可自定义）。 */
  public static confirmCancelLabel: string = '取消';
  /** 通用确认弹窗取消回调（点击取消按钮后执行；确认/遮罩关闭不触发）。 */
  public static confirmCancelCallback: (() => void) | null = null;

  // ===== 书架分组命名弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 分组命名弹窗标题（新建分组 / 重命名分组）。 */
  public static shelfGroupNameTitle: string = '新建分组';
  /** 分组名输入框当前值。 */
  public static shelfGroupNameValue: string = '';
  /** 分组命名弹窗是否展示加锁开关（仅新建分组）。 */
  public static shelfGroupNameShowLock: boolean = false;
  /** 分组命名弹窗加锁开关当前值（仅新建分组）。 */
  public static shelfGroupNameLock: boolean = false;
  /** 分组名确认回调（校验通过后触发，回传 trim 后的名称与是否加锁；取消/关闭不触发）。 */
  private static shelfGroupNameConfirm: ((name: string, locked: boolean) => void) | null = null;

  // ===== 跳转排序弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 「跳转排序」目标序号（打开前赋初值，弹窗内编辑）。 */
  public static sortJumpValue: string = '';
  /** 「跳转排序」允许的最大序号（打开前由调用方赋值）。 */
  public static sortJumpMax: number = 0;
  /** 「跳转排序」确认回调（target 为 0 基索引；取消/关闭不触发）。 */
  private static sortJumpConfirm: ((target: number) => void) | null = null;

  // ===== 分组密码弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 分组密码弹窗标题（输入分组密码 / 设置分组密码）。 */
  public static groupPasswordTitle: string = '输入分组密码';
  /** 分组密码输入框当前值（4-8 位数字）。 */
  public static groupPasswordValue: string = '';
  /** 分组密码确认回调（回传输入密码；取消/关闭不触发）。 */
  private static groupPasswordConfirm: ((pwd: string) => void) | null = null;

  // ===== 自定义颜色弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 自定义颜色弹窗：取色器起始色。 */
  public static customColorInitial: string = '#FF7A3D';
  /** 自定义颜色弹窗：当前拖选色（确认后回传，取消丢弃）。 */
  public static customColorPicked: string = '#FF7A3D';
  /** 自定义颜色弹窗：是否开启名称输入模式（阅读设置/主题编辑的色板入口开启）。 */
  public static customColorWithName: boolean = false;
  /** 自定义颜色弹窗：名称输入框当前值（最多 8 字）。 */
  public static customColorName: string = '';
  /** 自定义颜色弹窗确认回调（确认后执行并回传所选色与名称；取消/关闭不触发）。 */
  private static customColorConfirmCallback: ((result: FqCustomColorResult) => void) | null = null;

  // ===== WebDAV 备份选择弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 远端备份条目列表。 */
  public static webdavBackupEntries: FqWebDavBackupEntry[] = [];
  /** 当前选中条目下标。 */
  public static webdavBackupIndex: number = 0;
  /** 选中确认回调（回传备份文件名；取消/关闭不触发）。 */
  private static webdavBackupPick: ((fileName: string) => void) | null = null;

  // ===== WebDAV 备份保留数量弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 保留数量输入文本。 */
  public static webdavCountValue: string = '';
  /** 保留数量确认回调（回传 1-50 整数；取消/关闭不触发）。 */
  private static webdavCountConfirm: ((count: number) => void) | null = null;

  // ===== 章节缓存限制弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 缓存上限输入文本（数值部分）。 */
  public static chapterCacheLimitValue: string = '';
  /** 缓存上限单位下标（0=MB，1=GB）。 */
  public static chapterCacheLimitUnitIndex: number = 0;
  /** 缓存上限确认回调（回传字节数；取消/关闭不触发）。 */
  private static chapterCacheLimitConfirm: ((bytes: number) => void) | null = null;

  // ===== 首页分类弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 当前类目（频道）下标（对齐 HomePage FQ_CHANNELS / FqCategoryStore FQ_CHANNEL_TREES）。 */
  public static homeCategoryChannel: number = 0;
  /** 当前一级 tab 下标。 */
  public static homeCategoryL1: number = 0;
  /** 当前二级组下标。 */
  public static homeCategoryGroup: number = 0;
  /** 当前三级词下标（0 = 全部）。 */
  public static homeCategoryWord: number = 0;
  /** 当前内容源（0 = 果子源，1 = 默认源；仅短剧/漫剧有源切换）。 */
  public static homeCategorySource: number = 1;
  /** 选词回调（点三级词或「全部」后触发；取消/关闭不触发）。 */
  private static homeCategoryPick:
    ((channel: number, l1: number, group: number, word: number, source: number) => void) | null = null;

  // ===== 发现页分类弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 发现页当前书源分类列表。 */
  public static exploreCategoryKinds: FqLegadoExploreKind[] = [];
  /** 发现页当前分类下标。 */
  public static exploreCategoryIndex: number = 0;
  /** 选分类回调（点分类词后触发；取消/关闭不触发）。 */
  private static exploreCategoryPick: ((index: number) => void) | null = null;

  // ===== 发现页书源选择弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 发现页书源选择候选列表（启用书源）。 */
  public static exploreSourceEntries: FqLegadoSourceEntry[] = [];
  /** 发现页当前书源地址。 */
  public static exploreSourceCurrentUrl: string = '';
  /** 选书源回调（点书源行后触发；取消/关闭不触发）。 */
  private static exploreSourcePick: ((sourceUrl: string) => void) | null = null;

  // ===== 书源分组弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 书源分组候选列表。 */
  public static legadoGroupEntries: string[] = [];
  /** 书源分组当前选中（空串 = 空分组项）。 */
  public static legadoGroupCurrent: string = '';
  /** 空分组项文案（筛选「全部」/ 批量转移分组「清除分组」）。 */
  public static legadoGroupEmptyLabel: string = '全部';
  /** 选分组回调（点分组词后触发；取消/关闭不触发）。 */
  private static legadoGroupPick: ((group: string) => void) | null = null;
  /** 点选后的待执行回调（弹窗完全消失后由宿主 onDidDisappear 执行；
   *  回调内可安全打开下一个弹窗——同控制器关闭中重开会得到空白内容）。 */
  private static legadoGroupPendingPick: ((group: string) => void) | null = null;
  /** 待执行回调携带的分组名。 */
  private static legadoGroupPendingGroup: string = '';

  // ===== 免责声明弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 免责声明同意回调（点「同意」后执行；不同意/关闭不触发）。 */
  private static disclaimerAgree: (() => void) | null = null;
  /** 免责声明不同意回调（点「不同意」后执行；同意/关闭不触发）。 */
  private static disclaimerDisagree: (() => void) | null = null;

  // ===== 自定义阅读主题编辑弹窗参数（独立宿主弹窗，打开前由调用方赋值，关闭后自动清空） =====
  /** 编辑中主题名称（输入框双向值）。 */
  public static readerThemeName: string = '';
  /** 编辑中浅色模式背景图路径。 */
  public static readerThemeLightBg: string = '';
  /** 编辑中浅色模式背景色（空 = 透明/未设置）。 */
  public static readerThemeLightBgColor: string = '';
  /** 编辑中浅色模式正文字色（空 = 默认墨黑）。 */
  public static readerThemeLightFontColor: string = '';
  /** 编辑中浅色模式字号（0 = 跟随全局）。 */
  public static readerThemeLightFontSize: number = 0;
  /** 编辑中浅色模式字体档位（-1 = 跟随全局）。 */
  public static readerThemeLightFontIndex: number = -1;
  /** 编辑中浅色模式自定义字体 id（fontIndex=3 时生效）。 */
  public static readerThemeLightCustomFontId: string = '';
  /** 编辑中浅色模式系统字体族名（fontIndex=4 时生效）。 */
  public static readerThemeLightSystemFontFamily: string = '';
  /** 编辑中浅色模式行距（0 = 跟随全局）。 */
  public static readerThemeLightLineHeight: number = 0;
  /** 编辑中深色模式背景图路径。 */
  public static readerThemeDarkBg: string = '';
  /** 编辑中深色模式背景色（空 = 透明/未设置）。 */
  public static readerThemeDarkBgColor: string = '';
  /** 编辑中深色模式正文字色（空 = 默认夜间灰）。 */
  public static readerThemeDarkFontColor: string = '';
  /** 编辑中深色模式字号（0 = 跟随全局）。 */
  public static readerThemeDarkFontSize: number = 0;
  /** 编辑中深色模式字体档位（-1 = 跟随全局）。 */
  public static readerThemeDarkFontIndex: number = -1;
  /** 编辑中深色模式自定义字体 id（fontIndex=3 时生效）。 */
  public static readerThemeDarkCustomFontId: string = '';
  /** 编辑中深色模式系统字体族名（fontIndex=4 时生效）。 */
  public static readerThemeDarkSystemFontFamily: string = '';
  /** 编辑中深色模式行距（0 = 跟随全局）。 */
  public static readerThemeDarkLineHeight: number = 0;
  /** 编辑中浅色模式对话高亮配置（override=false 跟随全局）。 */
  public static readerThemeLightHeaderOffset: number = 0;
  public static readerThemeLightHeaderOffsetOn: boolean = false;
  public static readerThemeLightFooterOffset: number = 0;
  public static readerThemeLightFooterOffsetOn: boolean = false;
  public static readerThemeLightSideAvoid: number = 0;
  public static readerThemeLightSideAvoidOn: boolean = false;
  public static readerThemeDarkHeaderOffset: number = 0;
  public static readerThemeDarkHeaderOffsetOn: boolean = false;
  public static readerThemeDarkFooterOffset: number = 0;
  public static readerThemeDarkFooterOffsetOn: boolean = false;
  public static readerThemeDarkSideAvoid: number = 0;
  public static readerThemeDarkSideAvoidOn: boolean = false;
  public static readerThemeLightDialogue: FqThemeDialogueConfig = new FqThemeDialogueConfig();
  /** 编辑中深色模式对话高亮配置（override=false 跟随全局）。 */
  public static readerThemeDarkDialogue: FqThemeDialogueConfig = new FqThemeDialogueConfig();
  /** 保存回调（保存按钮触发，回传双模式草稿；取消/关闭不触发）。 */
  private static readerThemeSaveCallback: ((draft: FqCustomReaderTheme) => void) | null = null;
  /** 删除回调（弹窗内「删除该主题」触发；取消/关闭不触发）。 */
  private static readerThemeDeleteCallback: ((id: string) => void) | null = null;
  /** 名称实时回调（输入框逐字触发，设置弹窗主题行标签即时跟随；仅编辑模式）。 */
  private static readerThemeNameLiveCallback: ((id: string, name: string) => void) | null = null;
  /** 编辑中的主题 id（空串 = 新建模式）。 */
  private static readerThemeEditId: string = '';
  /** 本次编辑会话新导入、尚未随保存落账的背景图文件（取消/关闭时删除清理）。 */
  private static readerThemeImportedFiles: string[] = [];
  /** 待执行的删除（点「删除该主题」后先关编辑弹窗，等弹窗完全消失再弹确认——
   *  立即重开会与关闭中的同一控制器冲突并撞 key 清理，出现空白确认弹窗）。 */
  private static readerThemePendingDeleteId: string = '';
  private static readerThemePendingDeleteCallback: ((id: string) => void) | null = null;

  // ===== 红果扫码登录弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 扫码成功回调（回传登录 cookie；取消/关闭不触发）。 */
  private static hongguoQrSuccess: ((cookie: string) => void) | null = null;

  // ===== 红果验证码登录弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 验证码登录成功回调（回传登录 cookie；取消/关闭不触发）。 */
  private static hongguoSmsSuccess: ((cookie: string) => void) | null = null;

  // ===== TTS 引擎导入弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** TTS 导入弹窗文本域当前值。 */
  public static ttsImportValue: string = '';
  /** TTS 导入确认回调（回传文本；取消/关闭不触发）。 */
  private static ttsImportConfirm: ((text: string) => void) | null = null;

  // ===== TTS 网络导入弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** TTS 网络导入输入框当前值（http(s) 配置地址）。 */
  public static ttsNetImportValue: string = '';
  /** TTS 网络导入确认回调（回传 URL；取消/关闭不触发）。 */
  private static ttsNetImportConfirm: ((url: string) => void) | null = null;

  // ===== TTS 引擎密钥弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** TTS 引擎密钥弹窗输入框当前值。 */
  public static ttsTokenValue: string = '';
  /** TTS 引擎密钥弹窗说明文案（引擎 token.label 声明；空串不显示）。 */
  public static ttsTokenLabel: string = '';
  /** TTS 引擎密钥确认回调（回传 trim 后密钥；空串 = 清除；取消/关闭不触发）。 */
  private static ttsTokenConfirm: ((value: string) => void) | null = null;

  // ===== 通用文本输入弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 通用文本输入弹窗标题。 */
  public static textInputTitle: string = '';
  /** 通用文本输入弹窗输入框当前值。 */
  public static textInputValue: string = '';
  /** 通用文本输入弹窗输入框占位文本。 */
  public static textInputPlaceholder: string = '';
  /** 通用文本输入弹窗说明小字（空串不显示）。 */
  public static textInputHint: string = '';
  /** 通用文本输入弹窗确认按钮文案（默认「保存」）。 */
  public static textInputConfirmLabel: string = '保存';
  /** 通用文本输入确认回调（回传 trim 后输入；取消/关闭不触发）。 */
  private static textInputConfirm: ((value: string) => void) | null = null;
  /** 通用文本输入是否按数值输入校验（范围 min~max 整数，超出钳制）。 */
  private static textInputNumberOn: boolean = false;
  private static textInputNumberMin: number = 0;
  private static textInputNumberMax: number = 0;
  /** 数值输入确认回调（回传钳制后整数；取消/关闭不触发）。 */
  private static textInputNumberConfirm: ((value: number) => void) | null = null;

  // ===== 通用多行文本输入弹窗参数（打开前由调用方赋值，弹窗关闭后自动清空） =====
  /** 通用多行文本输入弹窗标题。 */
  public static multiTextInputTitle: string = '';
  /** 通用多行文本输入弹窗文本域当前值。 */
  public static multiTextInputValue: string = '';
  /** 通用多行文本输入弹窗文本域占位文本。 */
  public static multiTextInputPlaceholder: string = '';
  /** 通用多行文本输入弹窗说明小字（空串不显示）。 */
  public static multiTextInputHint: string = '';
  /** 通用多行文本输入弹窗文本域长度上限。 */
  public static multiTextInputMaxLength: number = 20000;
  /** 通用多行文本输入弹窗确认按钮文案（默认「导入」）。 */
  public static multiTextInputConfirmLabel: string = '导入';
  /** 通用多行文本输入弹窗是否在顶部显示自定义名称输入框。 */
  public static multiTextInputShowName: boolean = false;
  /** 通用多行文本输入弹窗顶部自定义名称输入框当前值。 */
  public static multiTextInputName: string = '';
  /** 通用多行文本输入确认回调（回传 trim 后文本与名称；取消/关闭不触发）。 */
  private static multiTextInputConfirm: ((text: string, name: string) => void) | null = null;

  // ===== 宿主注册动作（由持有 CustomDialogController 的页面注入） =====
  private static opener: (() => void) | null = null;
  private static toaster: ((message: string) => void) | null = null;
  private static closer: (() => void) | null = null;

  /** 注册弹窗宿主：opener 打开弹窗、toaster 轻提示、closer 关闭弹窗。 */
  public static Register(opener: () => void, toaster: (message: string) => void,
    closer: () => void): void {
    DialogManager.opener = opener;
    DialogManager.toaster = toaster;
    DialogManager.closer = closer;
  }

  /** 注销弹窗宿主（页面 aboutToDisappear 调用，防悬空回调与残留标识）。 */
  public static Unregister(): void {
    DialogManager.opener = null;
    DialogManager.toaster = null;
    DialogManager.closer = null;
    DialogManager.onDialogClosed = null;
    DialogManager.dialogChangeKey = '';
  }

  /** 打开弹窗：key 写入 dialogChangeKey 后交宿主打开，内容按 key 分发。 */
  public static OpenDialog(key: string): void {
    DialogManager.dialogChangeKey = key;
    if (DialogManager.opener !== null) {
      DialogManager.opener();
    }
  }

  /** 关闭弹窗（由弹窗内自定义动作完成后调用）。 */
  public static CloseDialog(): void {
    if (DialogManager.closer !== null) {
      DialogManager.closer();
    }
  }

  /** 弹窗内轻提示。 */
  public static Toast(message: string): void {
    if (DialogManager.toaster !== null) {
      DialogManager.toaster(message);
    }
  }

  /** 通用确认弹窗（移出书架/删除记录/清空书架/清空浏览历史等共用）：
   *  title 标题、message 正文、confirmLabel 确认按钮文案，onConfirm 点确认后执行（取消/关闭不触发）；
   *  cancelLabel/onCancel 可选：取消按钮自定义文案与回调（点击取消后执行，确认/遮罩关闭不触发）。 */
  public static ShowConfirm(title: string, message: string, confirmLabel: string, onConfirm: () => void,
    cancelLabel?: string, onCancel?: () => void): void {
    DialogManager.confirmTitle = title;
    DialogManager.confirmMessage = message;
    DialogManager.confirmLabel = confirmLabel;
    DialogManager.confirmCallback = onConfirm;
    DialogManager.confirmCancelLabel = cancelLabel === undefined ? '取消' : cancelLabel;
    DialogManager.confirmCancelCallback = onCancel === undefined ? null : onCancel;
    DialogManager.OpenDialog('通用确认');
  }

  /** 书架分组命名弹窗：title 标题（新建/重命名），initial 预填名称，
   *  showLock 是否展示加锁开关（仅新建），onConfirm 确认后回传名称与是否加锁。 */
  public static InputShelfGroupName(title: string, initial: string,
    onConfirm: (name: string, locked: boolean) => void, showLock: boolean = false): void {
    DialogManager.shelfGroupNameTitle = title;
    DialogManager.shelfGroupNameValue = initial;
    DialogManager.shelfGroupNameShowLock = showLock;
    DialogManager.shelfGroupNameLock = false;
    DialogManager.shelfGroupNameConfirm = onConfirm;
    DialogManager.OpenDialog('分组命名');
  }

  /** 跳转排序弹窗：index 当前行下标（预填序号 = index+1），max 条目总数，onConfirm 确认后回传目标（0 基）。 */
  public static InputSortJump(index: number, max: number, onConfirm: (target: number) => void): void {
    DialogManager.sortJumpValue = (index + 1).toString();
    DialogManager.sortJumpMax = max;
    DialogManager.sortJumpConfirm = onConfirm;
    DialogManager.OpenDialog('跳转排序');
  }

  /** 分组密码弹窗：title 标题（输入/设置分组密码），onConfirm 确认后回传密码（4-8 位数字）。 */
  public static ShowGroupPassword(title: string, onConfirm: (pwd: string) => void): void {
    DialogManager.groupPasswordTitle = title;
    DialogManager.groupPasswordValue = '';
    DialogManager.groupPasswordConfirm = onConfirm;
    DialogManager.OpenDialog('分组密码');
  }

  /** 自定义颜色弹窗（HSB 取色器 + 确认/取消）：initial 取色器起始色，
   *  withName 是否开启名称输入模式（默认关闭），initialName 名称预填；
   *  onConfirm 确认后回传所选色与名称（取消/关闭不触发）。 */
  public static ShowCustomColorPicker(initial: string, onConfirm: (result: FqCustomColorResult) => void,
    withName: boolean = false, initialName: string = ''): void {
    DialogManager.customColorInitial = initial;
    DialogManager.customColorPicked = initial;
    DialogManager.customColorWithName = withName;
    DialogManager.customColorName = withName ? initialName.trim().substring(0, 8) : '';
    DialogManager.customColorConfirmCallback = onConfirm;
    DialogManager.OpenDialog('自定义颜色');
  }

  /** WebDAV 远端备份选择弹窗：entries 远端备份列表（新在前），onPick 选中确认后回传备份文件名。 */
  public static SelectWebDavBackup(entries: FqWebDavBackupEntry[], onPick: (fileName: string) => void): void {
    DialogManager.webdavBackupEntries = entries;
    DialogManager.webdavBackupIndex = 0;
    DialogManager.webdavBackupPick = onPick;
    DialogManager.OpenDialog('选择WebDAV备份');
  }

  /** WebDAV 备份保留数量弹窗：current 当前值，onConfirm 确认后回传 1-50 整数。 */
  public static InputWebDavBackupCount(current: number, onConfirm: (count: number) => void): void {
    DialogManager.webdavCountValue = current.toString();
    DialogManager.webdavCountConfirm = onConfirm;
    DialogManager.OpenDialog('备份保留数量');
  }

  /** 章节缓存限制弹窗：currentBytes 当前上限（字节），onConfirm 确认后回传新上限（字节）。
   *  数值 + 单位（MB/GB）拆分预填：整 GB 优先 GB 档，否则 MB 整数档。 */
  public static InputChapterCacheLimit(currentBytes: number, onConfirm: (bytes: number) => void): void {
    const mb: number = 1024 * 1024;
    const gb: number = mb * 1024;
    if (currentBytes >= gb && currentBytes % gb === 0) {
      DialogManager.chapterCacheLimitValue = (currentBytes / gb).toString();
      DialogManager.chapterCacheLimitUnitIndex = 1;
    } else {
      DialogManager.chapterCacheLimitValue = Math.max(1, Math.round(currentBytes / mb)).toString();
      DialogManager.chapterCacheLimitUnitIndex = 0;
    }
    DialogManager.chapterCacheLimitConfirm = onConfirm;
    DialogManager.OpenDialog('章节缓存限制');
  }

  /** 首页分类弹窗（右上角「分类」按钮）：channel 类目（频道）下标，l1/group/word
   *  当前选中（word 0 = 全部），source 内容源（0 = 果子源，1 = 默认源；仅
   *  短剧/漫剧有效），onPick 选词回调（channel/source 可与打开时不同 = 弹窗内
   *  切换了类目/源；word>0 = 三级词下标+1，word=0 = 「全部」清分类）。 */
  public static ShowHomeCategory(channel: number, l1: number, group: number, word: number,
    source: number, onPick: (channel: number, l1: number, group: number, word: number,
      source: number) => void): void {
    DialogManager.homeCategoryChannel = channel;
    DialogManager.homeCategoryL1 = l1;
    DialogManager.homeCategoryGroup = group;
    DialogManager.homeCategoryWord = word;
    DialogManager.homeCategorySource = source === 0 ? 0 : 1;
    DialogManager.homeCategoryPick = onPick;
    DialogManager.OpenDialog('首页分类');
  }

  /** 分类弹窗选词（弹窗内点词/「全部」触发）：先关弹窗再回调（回调内不再开弹窗）。 */
  public static PickHomeCategory(channel: number, l1: number, group: number, word: number,
    source: number): void {
    const cb: ((channel: number, l1: number, group: number, word: number, source: number) => void) | null =
      DialogManager.homeCategoryPick;
    DialogManager.CloseDialog();
    if (cb !== null) {
      cb(channel, l1, group, word, source);
    }
  }

  /** 发现页分类弹窗（右上角「分类」按钮）：kinds 当前书源分类列表，
   *  index 当前分类下标，onPick 选分类回调（回传分类下标；取消/关闭不触发）。 */
  public static ShowExploreCategory(kinds: FqLegadoExploreKind[], index: number,
    onPick: (index: number) => void): void {
    DialogManager.exploreCategoryKinds = kinds;
    DialogManager.exploreCategoryIndex = index;
    DialogManager.exploreCategoryPick = onPick;
    DialogManager.OpenDialog('发现分类');
  }

  /** 发现页分类弹窗选分类（弹窗内点分类词触发）：先关弹窗再回调。 */
  public static PickExploreCategory(index: number): void {
    const cb: ((index: number) => void) | null = DialogManager.exploreCategoryPick;
    DialogManager.CloseDialog();
    if (cb !== null) {
      cb(index);
    }
  }

  /** 发现页书源选择弹窗（筛选行「书源」入口）：entries 候选书源（启用），
   *  currentUrl 当前书源地址，onPick 选书源回调（回传书源地址；取消/关闭不触发）。 */
  public static ShowExploreSourcePicker(entries: FqLegadoSourceEntry[], currentUrl: string,
    onPick: (sourceUrl: string) => void): void {
    DialogManager.exploreSourceEntries = entries;
    DialogManager.exploreSourceCurrentUrl = currentUrl;
    DialogManager.exploreSourcePick = onPick;
    DialogManager.OpenDialog('发现书源');
  }

  /** 发现页书源选择弹窗选书源（弹窗内点书源行触发）：先关弹窗再回调。 */
  public static PickExploreSource(sourceUrl: string): void {
    const cb: ((sourceUrl: string) => void) | null = DialogManager.exploreSourcePick;
    DialogManager.CloseDialog();
    if (cb !== null) {
      cb(sourceUrl);
    }
  }

  /** 书源分组弹窗（书源管理页分组条「全部」筛选 / 批量「转移分组」）：
   *  entries 候选分组列表，current 当前分组，emptyLabel 空分组项文案
   *  （筛选「全部」/ 转移「清除分组」），onPick 选分组回调（回传分组名，
   *  空串 = 空分组项；取消/关闭不触发）。 */
  public static ShowLegadoSourceGroups(entries: string[], current: string, emptyLabel: string,
    onPick: (group: string) => void): void {
    DialogManager.legadoGroupEntries = entries;
    DialogManager.legadoGroupCurrent = current;
    DialogManager.legadoGroupEmptyLabel = emptyLabel;
    DialogManager.legadoGroupPick = onPick;
    DialogManager.legadoGroupPendingPick = null;
    DialogManager.legadoGroupPendingGroup = '';
    DialogManager.OpenDialog('书源分组');
  }

  /** 书源分组弹窗选分组（弹窗内点分组词触发）：先关弹窗，回调暂存到
   *  弹窗完全消失后（宿主 onDidDisappear → RunPendingLegadoGroupPick）再执行，
   *  避免「关闭中立即重开下一个弹窗」导致新弹窗空白（2026-12-19 修复重命名分组空白）。 */
  public static PickLegadoSourceGroup(group: string): void {
    DialogManager.legadoGroupPendingPick = DialogManager.legadoGroupPick;
    DialogManager.legadoGroupPendingGroup = group;
    DialogManager.CloseDialog();
  }

  /** 书源分组弹窗完全消失后执行暂存选组回调（宿主 onDidDisappear 调用；
   *  回调内可再开「分组命名」等下一个弹窗，此时控制器已关闭完毕）。 */
  public static RunPendingLegadoGroupPick(): void {
    const cb: ((group: string) => void) | null = DialogManager.legadoGroupPendingPick;
    const group: string = DialogManager.legadoGroupPendingGroup;
    DialogManager.legadoGroupPendingPick = null;
    DialogManager.legadoGroupPendingGroup = '';
    if (cb !== null) {
      cb(group);
    }
  }

  /** 免责声明弹窗（首次启动）：onAgree 点「同意」后执行，onDisagree 点「不同意」后执行
   *  （弹窗点外部/返回不关闭，必须二选一）。 */
  public static ShowDisclaimer(onAgree: () => void, onDisagree: () => void): void {
    DialogManager.disclaimerAgree = onAgree;
    DialogManager.disclaimerDisagree = onDisagree;
    DialogManager.OpenDialog('免责声明');
  }

  /** 免责声明「同意」按钮（宿主按钮 action 调用，弹窗自动关闭）。 */
  public static AgreeDisclaimer(): void {
    const cb: (() => void) | null = DialogManager.disclaimerAgree;
    if (cb !== null) {
      cb();
    }
  }

  /** 免责声明「不同意」按钮（宿主按钮 action 调用，弹窗自动关闭）。 */
  public static DisagreeDisclaimer(): void {
    const cb: (() => void) | null = DialogManager.disclaimerDisagree;
    if (cb !== null) {
      cb();
    }
  }

  /** 红果扫码登录弹窗（导入红果收藏页「从红果账号读取」）：onSuccess 扫码确认后回传登录 cookie。 */
  public static ShowHongguoQrLogin(onSuccess: (cookie: string) => void): void {
    DialogManager.hongguoQrSuccess = onSuccess;
    DialogManager.OpenDialog('红果扫码登录');
  }

  /** 扫码确认（弹窗内容组件轮询到 confirmed 后调用）：关弹窗并回调打开页。 */
  public static ConfirmHongguoQrLogin(cookie: string): void {
    const cb: ((cookie: string) => void) | null = DialogManager.hongguoQrSuccess;
    DialogManager.CloseDialog();
    if (cb !== null) {
      cb(cookie);
    }
  }

  /** 红果验证码登录弹窗（导入红果收藏页菜单「验证码登录」）：onSuccess 验证通过后回传登录 cookie。 */
  public static ShowHongguoSmsLogin(onSuccess: (cookie: string) => void): void {
    DialogManager.hongguoSmsSuccess = onSuccess;
    DialogManager.OpenDialog('红果验证码登录');
  }

  /** 验证码登录成功（弹窗内容组件校验通过后调用）：关弹窗并回调。 */
  public static ConfirmHongguoSmsLogin(cookie: string): void {
    const cb: ((cookie: string) => void) | null = DialogManager.hongguoSmsSuccess;
    DialogManager.CloseDialog();
    if (cb !== null) {
      cb(cookie);
    }
  }

  /** TTS 引擎导入弹窗：initial 预填文本，onConfirm 确认后回传用户输入文本。 */
  public static InputTtsImport(initial: string, onConfirm: (text: string) => void): void {
    DialogManager.ttsImportValue = initial;
    DialogManager.ttsImportConfirm = onConfirm;
    DialogManager.OpenDialog('TTS引擎导入');
  }

  /** TTS 网络导入弹窗：initial 预填 URL，onConfirm 确认后回传下载地址。 */
  public static InputTtsNetImport(initial: string, onConfirm: (url: string) => void): void {
    DialogManager.ttsNetImportValue = initial;
    DialogManager.ttsNetImportConfirm = onConfirm;
    DialogManager.OpenDialog('TTS网络导入');
  }

  /** TTS 引擎密钥弹窗：label 密钥说明（引擎 token.label 声明），initial 预填密钥，
   *  onConfirm 确认后回传 trim 后密钥（空串 = 清除）。 */
  public static InputTtsToken(label: string, initial: string,
    onConfirm: (value: string) => void): void {
    DialogManager.ttsTokenLabel = label;
    DialogManager.ttsTokenValue = initial;
    DialogManager.ttsTokenConfirm = onConfirm;
    DialogManager.OpenDialog('TTS引擎密钥');
  }

  /** 通用文本输入弹窗：title 标题、initial 预填、placeholder 占位文本、
   *  hint 说明小字（空串不显示）、confirmLabel 确认按钮文案（默认「保存」），
   *  onConfirm 确认后回传 trim 后输入（取消/关闭不触发）。 */
  public static InputTextField(title: string, initial: string, placeholder: string,
    hint: string, onConfirm: (value: string) => void, confirmLabel: string = '保存'): void {
    DialogManager.textInputTitle = title;
    DialogManager.textInputValue = initial;
    DialogManager.textInputPlaceholder = placeholder;
    DialogManager.textInputHint = hint;
    DialogManager.textInputConfirmLabel = confirmLabel;
    DialogManager.textInputConfirm = onConfirm;
    DialogManager.textInputNumberOn = false;
    DialogManager.textInputNumberConfirm = null;
    DialogManager.OpenDialog('文本输入');
  }

  /** 数值输入弹窗（复用「文本输入」弹窗样式）：title 标题、initial 预填、placeholder 占位、
   *  hint 说明小字（空串不显示）、min/max 允许范围（整数，超出自动钳制并提示）、
   *  onConfirm 确认后回传钳制后整数（空/非数字不提交）。 */
  public static InputNumberField(title: string, initial: string, placeholder: string,
    hint: string, min: number, max: number, onConfirm: (value: number) => void,
    confirmLabel: string = '确定'): void {
    DialogManager.textInputTitle = title;
    DialogManager.textInputValue = initial;
    DialogManager.textInputPlaceholder = placeholder;
    DialogManager.textInputHint = hint;
    DialogManager.textInputConfirmLabel = confirmLabel;
    DialogManager.textInputConfirm = null;
    DialogManager.textInputNumberOn = true;
    DialogManager.textInputNumberMin = min;
    DialogManager.textInputNumberMax = max;
    DialogManager.textInputNumberConfirm = onConfirm;
    DialogManager.OpenDialog('文本输入');
  }

  /** 通用多行文本输入弹窗：title 标题、initial 预填、placeholder 占位文本、
   * hint 说明小字（空串不显示）、maxLength 文本域长度上限、confirmLabel 确认
   * 按钮文案（默认「导入」）、showName 是否显示顶部自定义名称输入框，
   * onConfirm 确认后回传 trim 后文本与名称（取消/关闭不触发）。 */
  public static InputMultiTextField(title: string, initial: string, placeholder: string,
    hint: string, maxLength: number, onConfirm: (text: string, name: string) => void,
    confirmLabel: string = '导入', showName: boolean = false, initialName: string = ''): void {
    DialogManager.multiTextInputTitle = title;
    DialogManager.multiTextInputValue = initial;
    DialogManager.multiTextInputPlaceholder = placeholder;
    DialogManager.multiTextInputHint = hint;
    DialogManager.multiTextInputMaxLength = maxLength > 0 ? maxLength : 20000;
    DialogManager.multiTextInputConfirmLabel = confirmLabel;
    DialogManager.multiTextInputShowName = showName;
    DialogManager.multiTextInputName = showName ? initialName : '';
    DialogManager.multiTextInputConfirm = onConfirm;
    DialogManager.OpenDialog('多行文本输入');
  }

  /** 自定义阅读主题编辑弹窗：initial 为待编辑主题（null = 新建模式，无删除行），
   *  onSave 保存回调（回传双模式草稿，id 为空 = 新建），onDelete 删除回调（仅编辑模式），
   *  onNameLive 名称实时回调（仅编辑模式，输入即写回主题行标签）。 */
  public static ShowReaderThemeEditor(initial: FqCustomReaderTheme | null,
    onSave: (draft: FqCustomReaderTheme) => void,
    onDelete: (id: string) => void,
    onNameLive: (id: string, name: string) => void): void {
    DialogManager.readerThemeEditId = initial === null ? '' : initial.id;
    DialogManager.readerThemeName = initial === null ? '' : initial.name;
    DialogManager.readerThemeLightBg = initial === null ? '' : initial.lightBgPath;
    DialogManager.readerThemeLightBgColor = initial === null ? '' : initial.lightBgColor;
    DialogManager.readerThemeLightFontColor = initial === null ? '' : initial.lightFontColor;
    DialogManager.readerThemeLightFontSize = initial === null ? 0 : initial.lightFontSize;
    DialogManager.readerThemeLightFontIndex = initial === null ? -1 : initial.lightFontIndex;
    DialogManager.readerThemeLightCustomFontId = initial === null ? '' : initial.lightCustomFontId;
    DialogManager.readerThemeLightSystemFontFamily = initial === null ? '' : initial.lightSystemFontFamily;
    DialogManager.readerThemeLightLineHeight = initial === null ? 0 : initial.lightLineHeight;
    DialogManager.readerThemeDarkBg = initial === null ? '' : initial.darkBgPath;
    DialogManager.readerThemeDarkBgColor = initial === null ? '' : initial.darkBgColor;
    DialogManager.readerThemeDarkFontColor = initial === null ? '' : initial.darkFontColor;
    DialogManager.readerThemeDarkFontSize = initial === null ? 0 : initial.darkFontSize;
    DialogManager.readerThemeDarkFontIndex = initial === null ? -1 : initial.darkFontIndex;
    DialogManager.readerThemeDarkCustomFontId = initial === null ? '' : initial.darkCustomFontId;
    DialogManager.readerThemeDarkSystemFontFamily = initial === null ? '' : initial.darkSystemFontFamily;
    DialogManager.readerThemeDarkLineHeight = initial === null ? 0 : initial.darkLineHeight;
    DialogManager.readerThemeLightHeaderOffsetOn = initial === null ? false : initial.lightHeaderOffsetOn;
    DialogManager.readerThemeLightHeaderOffset = initial === null ? 0 : initial.lightHeaderOffset;
    DialogManager.readerThemeLightFooterOffsetOn = initial === null ? false : initial.lightFooterOffsetOn;
    DialogManager.readerThemeLightFooterOffset = initial === null ? 0 : initial.lightFooterOffset;
    DialogManager.readerThemeLightSideAvoidOn = initial === null ? false : initial.lightSideAvoidOn;
    DialogManager.readerThemeLightSideAvoid = initial === null ? 0 : initial.lightSideAvoid;
    DialogManager.readerThemeDarkHeaderOffsetOn = initial === null ? false : initial.darkHeaderOffsetOn;
    DialogManager.readerThemeDarkHeaderOffset = initial === null ? 0 : initial.darkHeaderOffset;
    DialogManager.readerThemeDarkFooterOffsetOn = initial === null ? false : initial.darkFooterOffsetOn;
    DialogManager.readerThemeDarkFooterOffset = initial === null ? 0 : initial.darkFooterOffset;
    DialogManager.readerThemeDarkSideAvoidOn = initial === null ? false : initial.darkSideAvoidOn;
    DialogManager.readerThemeDarkSideAvoid = initial === null ? 0 : initial.darkSideAvoid;
    DialogManager.readerThemeLightDialogue =
      initial === null ? new FqThemeDialogueConfig() : initial.lightDialogue.clone();
    DialogManager.readerThemeDarkDialogue =
      initial === null ? new FqThemeDialogueConfig() : initial.darkDialogue.clone();
    DialogManager.readerThemeImportedFiles = [];
    DialogManager.readerThemeSaveCallback = onSave;
    DialogManager.readerThemeDeleteCallback = onDelete;
    DialogManager.readerThemeNameLiveCallback = onNameLive;
    DialogManager.OpenDialog('自定义主题编辑');
  }

  /** 编辑弹窗标题（新建/编辑）。 */
  public static ReaderThemeEditorTitle(): string {
    return DialogManager.readerThemeEditId.length === 0 ? '新建自定义主题' : '编辑自定义主题';
  }

  /** 编辑弹窗是否为编辑模式（非新建）。 */
  public static IsReaderThemeEditorEdit(): boolean {
    return DialogManager.readerThemeEditId.length > 0;
  }

  /** 编辑弹窗名称实时写回（输入框 onChange 逐字触发；新建模式忽略）。 */
  public static LiveReaderThemeName(name: string): void {
    const id: string = DialogManager.readerThemeEditId;
    const cb: ((id: string, name: string) => void) | null = DialogManager.readerThemeNameLiveCallback;
    if (cb !== null && id.length > 0) {
      cb(id, name);
    }
  }

  /** 编辑弹窗选图导入记账：新图 path 落入未保存清单；
   *  previous 为被顶替的旧图（若也是本次未保存导入则立即删除，防止孤儿文件）。 */
  public static TrackReaderThemeBgImport(previous: string, path: string): void {
    const list: string[] = DialogManager.readerThemeImportedFiles;
    const index: number = list.indexOf(previous);
    if (index >= 0) {
      list.splice(index, 1);
      try {
        fileIo.unlinkSync(previous);
      } catch (unlinkError) {
        // 文件可能已被清理
      }
    }
    if (path.length > 0) {
      list.push(path);
    }
  }

  /** 编辑弹窗保存成功：导入图片落账（保留文件，清空未保存清单）。 */
  public static SettleReaderThemeBgImports(): void {
    DialogManager.readerThemeImportedFiles = [];
  }

  /** 编辑弹窗保存（保存按钮 action 调用；弹窗自动关闭）：
   *  由双模式静态值组装草稿回调；新建模式双模式图均空时提示不保存。 */
  public static ConfirmReaderThemeEditor(): void {
    const id: string = DialogManager.readerThemeEditId;
    const cb: ((draft: FqCustomReaderTheme) => void) | null = DialogManager.readerThemeSaveCallback;
    if (cb === null) {
      return;
    }
    const draft: FqCustomReaderTheme = new FqCustomReaderTheme();
    draft.id = id;
    draft.name = DialogManager.readerThemeName;
    draft.lightBgPath = DialogManager.readerThemeLightBg;
    draft.lightBgColor = DialogManager.readerThemeLightBgColor;
    draft.lightFontColor = DialogManager.readerThemeLightFontColor;
    draft.lightFontSize = DialogManager.readerThemeLightFontSize;
    draft.lightFontIndex = DialogManager.readerThemeLightFontIndex;
    draft.lightCustomFontId = DialogManager.readerThemeLightCustomFontId;
    draft.lightSystemFontFamily = DialogManager.readerThemeLightSystemFontFamily;
    draft.lightLineHeight = DialogManager.readerThemeLightLineHeight;
    draft.darkBgPath = DialogManager.readerThemeDarkBg;
    draft.darkBgColor = DialogManager.readerThemeDarkBgColor;
    draft.darkFontColor = DialogManager.readerThemeDarkFontColor;
    draft.darkFontSize = DialogManager.readerThemeDarkFontSize;
    draft.darkFontIndex = DialogManager.readerThemeDarkFontIndex;
    draft.darkCustomFontId = DialogManager.readerThemeDarkCustomFontId;
    draft.darkSystemFontFamily = DialogManager.readerThemeDarkSystemFontFamily;
    draft.darkLineHeight = DialogManager.readerThemeDarkLineHeight;
    draft.lightHeaderOffsetOn = DialogManager.readerThemeLightHeaderOffsetOn;
    draft.lightHeaderOffset = DialogManager.readerThemeLightHeaderOffset;
    draft.lightFooterOffsetOn = DialogManager.readerThemeLightFooterOffsetOn;
    draft.lightFooterOffset = DialogManager.readerThemeLightFooterOffset;
    draft.lightSideAvoidOn = DialogManager.readerThemeLightSideAvoidOn;
    draft.lightSideAvoid = DialogManager.readerThemeLightSideAvoid;
    draft.darkHeaderOffsetOn = DialogManager.readerThemeDarkHeaderOffsetOn;
    draft.darkHeaderOffset = DialogManager.readerThemeDarkHeaderOffset;
    draft.darkFooterOffsetOn = DialogManager.readerThemeDarkFooterOffsetOn;
    draft.darkFooterOffset = DialogManager.readerThemeDarkFooterOffset;
    draft.darkSideAvoidOn = DialogManager.readerThemeDarkSideAvoidOn;
    draft.darkSideAvoid = DialogManager.readerThemeDarkSideAvoid;
    draft.lightDialogue = DialogManager.readerThemeLightDialogue.clone();
    draft.darkDialogue = DialogManager.readerThemeDarkDialogue.clone();
    if (draft.lightBgPath.length === 0 && draft.darkBgPath.length === 0
      && draft.lightBgColor.length === 0 && draft.darkBgColor.length === 0) {
      DialogManager.Toast('请至少选择一张背景图或一个背景色');
      return;
    }
    cb(draft);
  }

  /** 编辑弹窗删除：暂存删除目标并关闭编辑弹窗，确认弹窗等弹窗完全消失后由宿主 onDidDisappear 触发
   *  （关闭过程中立刻重开同一控制器会与 onWillDisappear 的 key 清理相撞，导致确认弹窗空白）。 */
  public static RequestReaderThemeEditorDelete(): void {
    const id: string = DialogManager.readerThemeEditId;
    const cb: ((id: string) => void) | null = DialogManager.readerThemeDeleteCallback;
    if (cb === null || id.length === 0) {
      return;
    }
    DialogManager.readerThemePendingDeleteId = id;
    DialogManager.readerThemePendingDeleteCallback = cb;
    DialogManager.CloseDialog();
  }

  /** 编辑弹窗完全消失后执行暂存的删除回调（回调内可再开通用确认弹窗，键已复位不再冲突）。 */
  public static RunPendingReaderThemeDelete(): void {
    const id: string = DialogManager.readerThemePendingDeleteId;
    const cb: ((id: string) => void) | null = DialogManager.readerThemePendingDeleteCallback;
    DialogManager.readerThemePendingDeleteId = '';
    DialogManager.readerThemePendingDeleteCallback = null;
    if (cb !== null && id.length > 0) {
      cb(id);
    }
  }

  /** 编辑弹窗消失清理（编辑弹窗宿主 onWillDisappear 调用）：
   *  未保存的新导入图片删除回收，一次性参数回收。 */
  public static ClearReaderThemeEditor(): void {
    for (const path of DialogManager.readerThemeImportedFiles) {
      try {
        fileIo.unlinkSync(path);
      } catch (unlinkError) {
        // 文件可能已被清理
      }
    }
    DialogManager.readerThemeImportedFiles = [];
    DialogManager.readerThemeEditId = '';
    DialogManager.readerThemeName = '';
    DialogManager.readerThemeLightBg = '';
    DialogManager.readerThemeLightBgColor = '';
    DialogManager.readerThemeLightFontColor = '';
    DialogManager.readerThemeLightFontSize = 0;
    DialogManager.readerThemeLightFontIndex = -1;
    DialogManager.readerThemeLightCustomFontId = '';
    DialogManager.readerThemeLightSystemFontFamily = '';
    DialogManager.readerThemeLightLineHeight = 0;
    DialogManager.readerThemeDarkBg = '';
    DialogManager.readerThemeDarkBgColor = '';
    DialogManager.readerThemeDarkFontColor = '';
    DialogManager.readerThemeDarkFontSize = 0;
    DialogManager.readerThemeDarkFontIndex = -1;
    DialogManager.readerThemeDarkCustomFontId = '';
    DialogManager.readerThemeDarkSystemFontFamily = '';
    DialogManager.readerThemeDarkLineHeight = 0;
    DialogManager.readerThemeLightHeaderOffset = 0;
    DialogManager.readerThemeLightHeaderOffsetOn = false;
    DialogManager.readerThemeLightFooterOffset = 0;
    DialogManager.readerThemeLightFooterOffsetOn = false;
    DialogManager.readerThemeLightSideAvoid = 0;
    DialogManager.readerThemeLightSideAvoidOn = false;
    DialogManager.readerThemeDarkHeaderOffset = 0;
    DialogManager.readerThemeDarkHeaderOffsetOn = false;
    DialogManager.readerThemeDarkFooterOffset = 0;
    DialogManager.readerThemeDarkFooterOffsetOn = false;
    DialogManager.readerThemeDarkSideAvoid = 0;
    DialogManager.readerThemeDarkSideAvoidOn = false;
    DialogManager.readerThemeLightDialogue = new FqThemeDialogueConfig();
    DialogManager.readerThemeDarkDialogue = new FqThemeDialogueConfig();
    DialogManager.readerThemeSaveCallback = null;
    DialogManager.readerThemeDeleteCallback = null;
    DialogManager.readerThemeNameLiveCallback = null;
  }

  /** 弹窗标题（宿主渲染时读取）。 */
  public static DialogTitle(key: string): ResourceStr {
    if (key === '通用确认') {
      return DialogManager.confirmTitle;
    }
    if (key === '自定义颜色') {
      return '自定义颜色';
    }
    if (key === '选择WebDAV备份') {
      return '选择备份文件';
    }
    if (key === '备份保留数量') {
      return '备份保留数量';
    }
    if (key === '章节缓存限制') {
      return '自动缓存上限';
    }
    if (key === '分组命名') {
      return DialogManager.shelfGroupNameTitle;
    }
    if (key === '跳转排序') {
      return '跳转排序';
    }
    if (key === '分组密码') {
      return DialogManager.groupPasswordTitle;
    }
    if (key === '红果扫码登录') {
      return '扫码登录红果';
    }
    if (key === '红果验证码登录') {
      return '验证码登录红果';
    }
    if (key === 'TTS引擎导入') {
      return '导入 TTS 引擎';
    }
    if (key === 'TTS网络导入') {
      return '网络导入 TTS 引擎';
    }
    if (key === 'TTS引擎密钥') {
      return '填写密钥';
    }
    if (key === '文本输入') {
      return DialogManager.textInputTitle;
    }
    if (key === '多行文本输入') {
      return DialogManager.multiTextInputTitle;
    }
    if (key === '书源说明') {
      return '书源使用说明';
    }
    if (key === '首页分类' || key === '发现分类') {
      return '分类';
    }
    if (key === '发现书源') {
      return '选择书源';
    }
    if (key === '书源分组') {
      return '书源分组';
    }
    if (key === '免责声明') {
      return '免责声明';
    }
    if (key === '自定义主题编辑') {
      return DialogManager.ReaderThemeEditorTitle();
    }
    if (key === '段评设置') {
      return '段评设置';
    }
    if (key === '自动翻页设置') {
      return '自动翻页设置';
    }
    return '';
  }

  /** 弹窗底部按钮（宿主渲染时读取；CustomContentDialog 点击按钮后自动关闭）。 */
  public static DialogButtons(key: string): Array<ButtonOptions> {
    // 免责声明：不同意（退出链路）/ 同意（主按钮），点外部/返回不关闭，必须二选一
    if (key === '免责声明') {
      const disagree: ButtonOptions = {
        value: '不同意',
        fontColor: appState.accentColor,
        buttonStyle: ButtonStyleMode.TEXTUAL,
        action: (): void => {
          DialogManager.DisagreeDisclaimer();
        }
      };
      const agree: ButtonOptions = {
        value: '同意',
        fontColor: Color.White,
        background: appState.accentColor,
        buttonStyle: ButtonStyleMode.TEXTUAL,
        action: (): void => {
          DialogManager.AgreeDisclaimer();
        }
      };
      return [disagree, agree];
    }
    if (key === '通用确认' || key === '自定义颜色' ||
      key === '选择WebDAV备份' || key === '备份保留数量' || key === '自定义主题编辑' ||
      key === '章节缓存限制' || key === '分组命名' || key === '跳转排序' || key === '分组密码' ||
      key === 'TTS引擎导入' || key === 'TTS网络导入' || key === 'TTS引擎密钥' ||
      key === '文本输入' || key === '多行文本输入') {
      // 通用确认弹窗支持自定义取消文案与取消回调（分享进度「保持我的进度」等二选一场景）
      let cancelLabel: string = '取消';
      let cancelAction: (() => void) | null = null;
      if (key === '通用确认') {
        cancelLabel = DialogManager.confirmCancelLabel;
        cancelAction = DialogManager.confirmCancelCallback;
      }
      const cancel: ButtonOptions = {
        value: cancelLabel,
        fontColor: appState.accentColor,
        buttonStyle: ButtonStyleMode.TEXTUAL,
        action: (): void => {
          if (cancelAction !== null) {
            cancelAction();
          }
        }
      };
      let confirmLabel: string = '确认';
      if (key === '通用确认') {
        confirmLabel = DialogManager.confirmLabel;
      } else if (key === '选择WebDAV备份') {
        confirmLabel = '恢复';
      } else if (key === '备份保留数量') {
        confirmLabel = '确定';
      } else if (key === '自定义主题编辑') {
        confirmLabel = '保存';
      } else if (key === '章节缓存限制') {
        confirmLabel = '保存';
      } else if (key === '分组命名') {
        confirmLabel = '保存';
      } else if (key === '跳转排序') {
        confirmLabel = '确定';
      } else if (key === '分组密码') {
        confirmLabel = '确定';
      } else if (key === 'TTS引擎导入') {
        confirmLabel = '导入';
      } else if (key === 'TTS网络导入') {
        confirmLabel = '下载';
      } else if (key === 'TTS引擎密钥') {
        confirmLabel = '保存';
      } else if (key === '文本输入') {
        confirmLabel = DialogManager.textInputConfirmLabel;
      } else if (key === '多行文本输入') {
        confirmLabel = DialogManager.multiTextInputConfirmLabel;
      }
      const confirm: ButtonOptions = {
        value: confirmLabel,
        fontColor: Color.White,
        background: appState.accentColor,
        buttonStyle: ButtonStyleMode.TEXTUAL,
        action: (): void => {
          DialogManager.ConfirmButtonDialog(key);
        }
      };
      return [cancel, confirm];
    }
    // 段评设置 / 自动翻页设置：单按钮「完成」（内容即改即生效，点击关闭返回阅读设置）
    if (key === '段评设置' || key === '自动翻页设置') {
      const done: ButtonOptions = {
        value: '完成',
        fontColor: Color.White,
        background: appState.accentColor,
        buttonStyle: ButtonStyleMode.TEXTUAL,
        action: (): void => {
        }
      };
      return [done];
    }
    // 书源说明：单按钮「我知道了」（首进书源管理页展示，点击即关闭）
    if (key === '书源说明') {
      const known: ButtonOptions = {
        value: '我知道了',
        fontColor: Color.White,
        background: appState.accentColor,
        buttonStyle: ButtonStyleMode.TEXTUAL,
        action: (): void => {
        }
      };
      return [known];
    }
    return [];
  }

  /** 弹窗确认键回调（宿主按钮 action 调用）。 */
  public static ConfirmButtonDialog(key: string): void {
    if (key === '通用确认') {
      const cb: (() => void) | null = DialogManager.confirmCallback;
      if (cb !== null) {
        cb();
      }
    }
    if (key === '自定义颜色') {
      const cb: ((result: FqCustomColorResult) => void) | null = DialogManager.customColorConfirmCallback;
      if (cb !== null) {
        const name: string = DialogManager.customColorWithName
          ? DialogManager.customColorName.trim().substring(0, 8) : '';
        cb(new FqCustomColorResult(DialogManager.customColorPicked, name));
      }
    }
    if (key === '自定义主题编辑') {
      DialogManager.ConfirmReaderThemeEditor();
    }
    if (key === '选择WebDAV备份') {
      const index: number = DialogManager.webdavBackupIndex;
      const entries: FqWebDavBackupEntry[] = DialogManager.webdavBackupEntries;
      const pick: ((fileName: string) => void) | null = DialogManager.webdavBackupPick;
      if (index >= 0 && index < entries.length && pick !== null) {
        pick(entries[index].fileName);
      }
    }
    if (key === '备份保留数量') {
      const count: number = parseInt(DialogManager.webdavCountValue, 10);
      if (Number.isNaN(count) || count < 1 || count > 50) {
        DialogManager.Toast('请输入 1-50 之间的整数');
        return;
      }
      const cb: ((value: number) => void) | null = DialogManager.webdavCountConfirm;
      if (cb !== null) {
        cb(count);
      }
    }
    if (key === '章节缓存限制') {
      const mb: number = 1024 * 1024;
      const gb: number = mb * 1024;
      const value: number = parseFloat(DialogManager.chapterCacheLimitValue);
      if (Number.isNaN(value) || value <= 0) {
        DialogManager.Toast('请输入大于 0 的数值');
        return;
      }
      const bytes: number = DialogManager.chapterCacheLimitUnitIndex === 1 ? value * gb : value * mb;
      if (bytes < mb) {
        DialogManager.Toast('自动缓存上限最小 1 MB');
        return;
      }
      if (bytes > 100 * gb) {
        DialogManager.Toast('自动缓存上限最大 100 GB');
        return;
      }
      const cb: ((limitBytes: number) => void) | null = DialogManager.chapterCacheLimitConfirm;
      if (cb !== null) {
        cb(bytes);
      }
    }
    if (key === '分组命名') {
      const name: string = DialogManager.shelfGroupNameValue.trim();
      if (name.length === 0 || name.length > 30) {
        DialogManager.Toast('分组名称需要 1~30 个字');
        return;
      }
      const cb: ((name: string, locked: boolean) => void) | null = DialogManager.shelfGroupNameConfirm;
      if (cb !== null) {
        cb(name, DialogManager.shelfGroupNameShowLock && DialogManager.shelfGroupNameLock);
      }
    }
    if (key === '跳转排序') {
      const target: number = parseInt(DialogManager.sortJumpValue, 10);
      if (Number.isNaN(target) || target < 1 || target > DialogManager.sortJumpMax) {
        DialogManager.Toast(`请输入 1-${DialogManager.sortJumpMax.toString()} 之间的序号`);
        return;
      }
      const cb: ((target: number) => void) | null = DialogManager.sortJumpConfirm;
      if (cb !== null) {
        cb(target - 1);
      }
    }
    if (key === '分组密码') {
      const pwd: string = DialogManager.groupPasswordValue;
      if (!/^\d{4,8}$/.test(pwd)) {
        DialogManager.Toast('密码需为 4-8 位数字');
        return;
      }
      const cb: ((pwd: string) => void) | null = DialogManager.groupPasswordConfirm;
      if (cb !== null) {
        cb(pwd);
      }
    }
    if (key === 'TTS引擎导入') {
      const text: string = DialogManager.ttsImportValue.trim();
      if (text.length === 0) {
        DialogManager.Toast('请粘贴或输入 httpTTS 引擎 JSON');
        return;
      }
      const cb: ((text: string) => void) | null = DialogManager.ttsImportConfirm;
      if (cb !== null) {
        cb(text);
      }
    }
    if (key === 'TTS网络导入') {
      const url: string = DialogManager.ttsNetImportValue.trim();
      if (!url.startsWith('http://') && !url.startsWith('https://')) {
        DialogManager.Toast('请输入有效的 http(s) 配置地址');
        return;
      }
      const cb: ((url: string) => void) | null = DialogManager.ttsNetImportConfirm;
      if (cb !== null) {
        cb(url);
      }
    }
    if (key === 'TTS引擎密钥') {
      const value: string = DialogManager.ttsTokenValue.trim();
      if (value.length > 512) {
        DialogManager.Toast('密钥长度需不超过 512 字符');
        return;
      }
      const cb: ((value: string) => void) | null = DialogManager.ttsTokenConfirm;
      if (cb !== null) {
        cb(value);
      }
    }
    if (key === '文本输入') {
      const value: string = DialogManager.textInputValue.trim();
      if (DialogManager.textInputNumberOn) {
        if (!/^[+-]?\d+$/.test(value)) {
          DialogManager.Toast(`请输入 ${DialogManager.textInputNumberMin}~${DialogManager.textInputNumberMax} 的数字`);
          return;
        }
        let parsed: number = parseInt(value, 10);
        if (parsed < DialogManager.textInputNumberMin) {
          parsed = DialogManager.textInputNumberMin;
          DialogManager.Toast(`已调整为最小值 ${parsed}`);
        } else if (parsed > DialogManager.textInputNumberMax) {
          parsed = DialogManager.textInputNumberMax;
          DialogManager.Toast(`已调整为最大值 ${parsed}`);
        }
        const numCb: ((value: number) => void) | null = DialogManager.textInputNumberConfirm;
        if (numCb !== null) {
          numCb(parsed);
        }
        return;
      }
      const cb: ((value: string) => void) | null = DialogManager.textInputConfirm;
      if (cb !== null) {
        cb(value);
      }
    }
    if (key === '多行文本输入') {
      const text: string = DialogManager.multiTextInputValue.trim();
      if (text.length === 0) {
        DialogManager.Toast('请输入内容');
        return;
      }
      const name: string = DialogManager.multiTextInputName.trim();
      const cb: ((text: string, name: string) => void) | null = DialogManager.multiTextInputConfirm;
      if (cb !== null) {
        cb(text, name);
      }
    }
  }

  /** 弹窗消失清理（宿主 onWillDisappear 调用）：清标识、触发一次性关闭回调。 */
  public static DisappearDialog(key: string): void {
    if (key !== DialogManager.dialogChangeKey) {
      return;
    }
    DialogManager.dialogChangeKey = '';
    // 通用确认弹窗参数一次性，关闭后清理（取消/关闭不触发确认回调）
    if (key === '通用确认') {
      DialogManager.confirmTitle = '';
      DialogManager.confirmMessage = '';
      DialogManager.confirmLabel = '确定';
      DialogManager.confirmCallback = null;
      DialogManager.confirmCancelLabel = '取消';
      DialogManager.confirmCancelCallback = null;
    }
    // 自定义颜色弹窗参数一次性，关闭后清理（取消丢弃拖选色）
    if (key === '自定义颜色') {
      DialogManager.customColorInitial = '#FF7A3D';
      DialogManager.customColorPicked = '#FF7A3D';
      DialogManager.customColorWithName = false;
      DialogManager.customColorName = '';
      DialogManager.customColorConfirmCallback = null;
    }
    // WebDAV 备份选择弹窗参数一次性，关闭后清理
    if (key === '选择WebDAV备份') {
      DialogManager.webdavBackupEntries = [];
      DialogManager.webdavBackupIndex = 0;
      DialogManager.webdavBackupPick = null;
    }
    // WebDAV 备份保留数量弹窗参数一次性，关闭后清理
    if (key === '备份保留数量') {
      DialogManager.webdavCountValue = '';
      DialogManager.webdavCountConfirm = null;
    }
    // 章节缓存限制弹窗参数一次性，关闭后清理
    if (key === '章节缓存限制') {
      DialogManager.chapterCacheLimitValue = '';
      DialogManager.chapterCacheLimitUnitIndex = 0;
      DialogManager.chapterCacheLimitConfirm = null;
    }
    // 书架分组命名弹窗参数一次性，关闭后清理
    if (key === '分组命名') {
      DialogManager.shelfGroupNameTitle = '新建分组';
      DialogManager.shelfGroupNameValue = '';
      DialogManager.shelfGroupNameShowLock = false;
      DialogManager.shelfGroupNameLock = false;
      DialogManager.shelfGroupNameConfirm = null;
    }
    // 跳转排序弹窗参数一次性，关闭后清理
    if (key === '跳转排序') {
      DialogManager.sortJumpValue = '';
      DialogManager.sortJumpMax = 0;
      DialogManager.sortJumpConfirm = null;
    }
    // 分组密码弹窗参数一次性，关闭后清理
    if (key === '分组密码') {
      DialogManager.groupPasswordTitle = '输入分组密码';
      DialogManager.groupPasswordValue = '';
      DialogManager.groupPasswordConfirm = null;
    }
    // 首页分类弹窗参数一次性，关闭后清理
    if (key === '首页分类') {
      DialogManager.homeCategoryChannel = 0;
      DialogManager.homeCategoryL1 = 0;
      DialogManager.homeCategoryGroup = 0;
      DialogManager.homeCategoryWord = 0;
      DialogManager.homeCategorySource = 1;
      DialogManager.homeCategoryPick = null;
    }
    // 发现页分类弹窗参数一次性，关闭后清理
    if (key === '发现分类') {
      DialogManager.exploreCategoryKinds = [];
      DialogManager.exploreCategoryIndex = 0;
      DialogManager.exploreCategoryPick = null;
    }
    // 发现页书源选择弹窗参数一次性，关闭后清理
    if (key === '发现书源') {
      DialogManager.exploreSourceEntries = [];
      DialogManager.exploreSourceCurrentUrl = '';
      DialogManager.exploreSourcePick = null;
    }
    // 书源分组弹窗参数一次性，关闭后清理
    if (key === '书源分组') {
      DialogManager.legadoGroupEntries = [];
      DialogManager.legadoGroupCurrent = '';
      DialogManager.legadoGroupEmptyLabel = '全部';
      DialogManager.legadoGroupPick = null;
    }
    // 免责声明弹窗参数一次性，关闭后清理（按钮动作已触发对应回调）
    if (key === '免责声明') {
      DialogManager.disclaimerAgree = null;
      DialogManager.disclaimerDisagree = null;
    }
    // 红果扫码登录弹窗参数一次性，关闭后清理（取消/关闭不触发成功回调）
    if (key === '红果扫码登录') {
      DialogManager.hongguoQrSuccess = null;
    }
    // 红果验证码登录弹窗参数一次性，关闭后清理（取消/关闭不触发成功回调）
    if (key === '红果验证码登录') {
      DialogManager.hongguoSmsSuccess = null;
    }
    // TTS 引擎导入弹窗参数一次性，关闭后清理
    if (key === 'TTS引擎导入') {
      DialogManager.ttsImportValue = '';
      DialogManager.ttsImportConfirm = null;
    }
    // TTS 网络导入弹窗参数一次性，关闭后清理
    if (key === 'TTS网络导入') {
      DialogManager.ttsNetImportValue = '';
      DialogManager.ttsNetImportConfirm = null;
    }
    // TTS 引擎密钥弹窗参数一次性，关闭后清理
    if (key === 'TTS引擎密钥') {
      DialogManager.ttsTokenValue = '';
      DialogManager.ttsTokenLabel = '';
      DialogManager.ttsTokenConfirm = null;
    }
    // 通用文本输入弹窗参数一次性，关闭后清理
    if (key === '文本输入') {
      DialogManager.textInputTitle = '';
      DialogManager.textInputValue = '';
      DialogManager.textInputPlaceholder = '';
      DialogManager.textInputHint = '';
      DialogManager.textInputConfirmLabel = '保存';
      DialogManager.textInputConfirm = null;
      DialogManager.textInputNumberOn = false;
      DialogManager.textInputNumberMin = 0;
      DialogManager.textInputNumberMax = 0;
      DialogManager.textInputNumberConfirm = null;
    }
    // 通用多行文本输入弹窗参数一次性，关闭后清理
    if (key === '多行文本输入') {
      DialogManager.multiTextInputTitle = '';
      DialogManager.multiTextInputValue = '';
      DialogManager.multiTextInputPlaceholder = '';
      DialogManager.multiTextInputHint = '';
      DialogManager.multiTextInputMaxLength = 20000;
      DialogManager.multiTextInputConfirmLabel = '导入';
      DialogManager.multiTextInputShowName = false;
      DialogManager.multiTextInputName = '';
      DialogManager.multiTextInputConfirm = null;
    }
    const cb: (() => void) | null = DialogManager.onDialogClosed;
    DialogManager.onDialogClosed = null;
    if (cb !== null) {
      cb();
    }
  }
}
