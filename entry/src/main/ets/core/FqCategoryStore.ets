/**
 * 官方番茄小说分类词表（静态，转写自官方 .label/*.txt）。
 *
 * 结构对齐官方分类页：一级（弹窗顶部横向 tab）→ 二级组（左侧栏）→
 * 三级词（右侧网格）。各频道树见 FQ_CHANNEL_TREES（索引对齐 HomePage
 * FQ_CHANNELS：推荐/小说/短剧/漫剧/漫画/听书）：
 * - 推荐/小说：男生/女生/出版（.label 同名 txt；点击结果是否限类目由
 *   HomePage 分类源映射决定，树本身不携带搜索信息）；
 * - 短剧/漫剧：双源。番茄源（默认）为静态 cjs 官方词表（男频/女频 ×
 *   主题/设定/背景，内容走 t11 搜索）；果子源为 landpage 筛选面板活取树
 *   （男频/女频 × 主题/设定/背景/推荐/时间，词 id 服务端下发，见
 *   fqUpdateHgPanel / fqHgPanelTree，内容走 hongguo native discovery）；
 * - 漫画：男生/女生，二级组保持现有人工组（热门/男频/女频）；
 * - 听书：男生/女生，二级组用 听书分类.txt（其他）。
 * 出版词表每组首个「全部」与弹窗自带「全部」chip 语义重复，转写时剔除。
 */

import { FqHgPanelRow } from '../model/FqModels';

/** 分类二级组（弹窗左侧栏项）：label 组名 + categories 三级词。 */
export class FqCategoryGroup {
  readonly label: string;
  readonly categories: string[];

  constructor(label: string, categories: string[]) {
    this.label = label;
    this.categories = categories;
  }
}

/** 分类一级（弹窗顶部横向 tab）：label 一级名 + groups 二级组。 */
export class FqCategoryLevel1 {
  readonly label: string;
  readonly groups: FqCategoryGroup[];

  constructor(label: string, groups: FqCategoryGroup[]) {
    this.label = label;
    this.groups = groups;
  }
}

/** '组名:词1 词2 …' 行 → 二级组（格式非法返回 null）。 */
function fqParseGroup(line: string): FqCategoryGroup | null {
  const sep: number = line.indexOf(':');
  if (sep <= 0 || sep >= line.length - 1) {
    return null;
  }
  const label: string = line.substring(0, sep);
  const words: string[] = [];
  for (const word of line.substring(sep + 1).split(' ')) {
    if (word.length > 0) {
      words.push(word);
    }
  }
  return words.length > 0 ? new FqCategoryGroup(label, words) : null;
}

function fqParseGroups(lines: string[]): FqCategoryGroup[] {
  const groups: FqCategoryGroup[] = [];
  for (const line of lines) {
    const group: FqCategoryGroup | null = fqParseGroup(line);
    if (group !== null) {
      groups.push(group);
    }
  }
  return groups;
}

function fqLevel1(label: string, lines: string[]): FqCategoryLevel1 {
  return new FqCategoryLevel1(label, fqParseGroups(lines));
}

/** 男生一级（.label/男生分类.txt）。 */
const FQ_MALE_LINES: string[] = [
  '热门标签:悬疑 玄幻 都市 历史 衍生 种田 科幻末世 同人 奇幻仙侠 游戏体育 灾难 悬疑灵异 腹黑 1v1 无脑爽 搞笑轻松 无限流 悬疑推理 无女主 惊悚游戏 悬疑脑洞 规则怪谈 多女主',
  '主题:古代 末日求生 都市脑洞 宝可梦 历史古代 游戏动漫 男频衍生 轻小说 综漫 体育 玄幻脑洞 都市日常 西方奇幻 架空 异世大陆 都市生活 都市异能 东方玄幻 都市高武 克苏鲁 东方仙侠 历史脑洞 高武世界 第四天灾 仕途 异能 影视小说 抗战谍战 都市种田 国运 灵气复苏 综影视 武侠 天灾 开局 第一人称 断层 赛博朋克 谍战 武将 清朝 宋朝',
  '角色:单女主 扮猪吃虎 大小姐 特种兵 反派 大佬 校花 女帝 学霸 群像 游戏主播 特工 贵族 赘婿 奶爸 皇帝 神探 天才 战神赘婿 全能 神医',
  '情节:修仙 推理 灵异 重生 打脸 系统 风水秘术 穿越 末世 穿书 破案 电竞 双重生 捉鬼 星际 二次元 娱乐圈 迪化 黑化 无后宫 盗墓 求生 火影 神奇宝贝 动漫衍生 洪荒 美食 升级流 民国 宠物 网游 副本 乡村 仙侠 魂穿 诸天万界 海贼王 奇幻 发家致富 奥特同人 无敌 三国 斩神 基建 四合院 山海经 黑道 十日衍生 直播 职场 囤物资 钓鱼 双系统 海贼 九叔 鉴宝 都市修真 传统玄幻 外卖 灵魂互换 剑修 废土 神豪 都市江湖 海岛 空间 绝地逃生 聊天群 家庭 黑科技 卡牌 封神 争霸 科举 红楼衍生 西游衍生 高手下山 斩神衍生 剑道 龙珠 甄嬛衍生 漫威 公版衍生 大唐 大秦 如懿衍生 明朝',
];

/** 女生一级（.label/女生分类.txt）。 */
const FQ_FEMALE_LINES: string[] = [
  '热门标签:现代言情 悬疑 古代言情 纯爱 衍生 影视原著 追妻火葬场 病娇 虐恋情深 双男主 虐文 惊悚游戏 搞笑轻松 追妻 悬疑脑洞 悬疑推理 腹黑 无限流 玄幻言情 快穿 1v1 女扮男装 虐渣 无脑爽 甜宠 强强',
  '主题:幻想言情 科幻末世 异世穿越 女频悬疑 现言脑洞 古代 悬疑恋爱 游戏动漫 综漫 现言甜宠 宫斗宅斗 女频衍生 民国言情 青春甜宠 古言脑洞 豪门世家 天灾 武侠 现代 古言权谋 影视小说 日久生情 综影视 都市生活 仕途 独宠 古风世情 谍战 第一人称 职场商战',
  '角色:女强 豪门总裁 大女主 双病娇 无CP 白切黑 替身 扮猪吃虎 总裁 大小姐 忠犬 反派 萌宝 冰山 明星 大佬 作精 群像 宠妻 皇叔 游戏主播 学霸 团宠 王妃 公主 位尊权重 贵族 神探 双面 将军 医生 全能 戏精 古灵精怪 皇后 天才 精灵 天作之合 双学霸 厨娘 律师 嫡女 可盐可甜 毒医',
  '情节:灵异 末世 穿越 重生 男二上位 攻略反派 年代 带球跑 推理 破镜重圆 双洁 追夫 穿书 校园 风水秘术 系统 双女主 同人 星际 捉鬼 电竞 种田 打脸 年下 娱乐圈 破案 兽世 双重生 先婚后爱 暗恋 二次元 HE 青梅竹马 相爱相杀 真假千金 动漫衍生 契约婚姻 美食 黑化 剑修 民国 盗墓 游戏体育 养崽 囤物资 一见钟情 白月光 替嫁 今穿古 相互救赎 养成 年龄差 久别重逢 山海经 乡村 发家致富 直播 代嫁代娶 隐婚 魂穿 空间 基建 无敌 胎穿 宠夫 十日衍生 四合院 灵魂互换 古穿今 双系统 星光璀璨 封神 前世今生 情有独钟 清穿 斩神衍生 互宠 钓鱼 双向奔赴 职场 逃婚 群穿 家长里短 西游衍生 闪婚 婚恋 职场婚恋 逃荒 红楼衍生 古色古香 科举 甄嬛衍生 家庭 公版衍生 如懿衍生 医术 护短',
];

/** 出版一级（.label/出版分类.txt；各组首个「全部」与弹窗「全部」chip 重复，剔除）。 */
const FQ_PUBLISH_LINES: string[] = [
  '历史:中国历史 世界历史 历史小说 历史文化',
  '文学经典:中国名著 世界名著 外国文学 中国文学 当代文学 古代文学 诗歌散文 文学理论 古籍 国学',
  '影视小说:国内影视 国外影视',
  '精品小说:悬疑推理 科幻小说 武侠小说 玄幻小说 都市生活 现实小说 情感小说 青春文学 战争军旅',
  '社会文化:社会人文 社会科学 法律 传统文化 文化理论',
  '心理:心理学 少儿心理 心理疗愈',
  '个人成长:励志提升 思维智商 情商口才 职场经验',
  '经济管理:经济 财政 管理 理财 商业',
  '艺术:艺术文化 音乐舞蹈 绘画 摄影 鉴赏理论',
  '生活百科:运动健身 时尚美妆 美食休闲 家居旅游 风水占卜 百科常识 生活情感',
  '养生健康:医学 养生 两性',
  '家庭育儿:母婴孕产 亲子教育 童书童话 胎教早教',
  '科学技术:技术 科学 工业 农林牧渔 计算机 建筑园林',
  '教育学习:基础教育 高等教育 技能专业 语言学习 工具拓展',
  '人物传记:历史人物 科技人物 财经人物 政治人物 文艺名人',
  '哲学宗教:哲学 宗教',
  '政治军事:政治理论 党政图书 军事理论',
];

/** 短剧/漫剧番茄源分类词（fqapp 官方分类页 cjs 词表转写：
 *  主题 29 / 设定 42 / 背景 11，男女频共用；内容源为番茄 t11 搜索）。 */
const FQ_DRAMA_LINES: string[] = [
  '主题:现言 女性成长 脑洞 奇幻 玄幻 古言 战神 宫斗 仙侠 权谋 种田 年代爱情 悬疑 喜剧 青春 志怪 民国爱情 灵异 家国情怀 法律 刑侦 抗战 武侠 民国传奇 动作 求生 科幻 恐怖 商战',
  '设定:打脸虐渣 大男主 大女主 马甲 重生 穿越 系统 先婚后爱 家长里短 小人物 破镜重圆 神豪 豪门 强者回归 异能 传承觉醒 虐恋 医生 强强联合 赘婿逆袭 甜宠 娱乐圈 神医 青梅竹马 姐弟恋 玄学 追妻火葬场 业界精英 一见钟情 福宝 捞偏门 反派主角 萌宠 方言 双向救赎 白月光 灵魂互换 病娇 暴富 黑道 丧尸 特种兵',
  '背景:现代 都市 古代 乡村 年代 架空 职场 民国 校园 宫廷 荒岛',
];

/** 听书二级组（.label/听书分类.txt）。 */
const FQ_AUDIO_LINES: string[] = [
  '其他:女性 搞笑段子 情感故事 中国史 科普 心理 娱乐 名著解读 二次元 相声 夜话 儿童文学 儿童英语 近现代 美文 心理健康 法律 小品 世界史 国学历史 婚姻 自然科学 纪录 沟通表达 名人传 郭德纲 励志成功 散文戏剧 新闻 国学 经管商业 美食烹饪 戏曲 魏晋南北朝 战争史 职业职场 唐宋 佛学 评书 投资理财 艺术 社科 孕期保健 文化 健康养生 产后护理 旅游 明清 胎教早教 亲子健康 田连元 秦汉 刘兰芳 单田芳 袁阔成',
];

/** 漫画二级组（仅热门，保持现有人工词表）。 */
const FQ_MANGA_LINES: string[] = [
  '热门:恋爱 搞笑 热血 玄幻 都市 古风 科幻 冒险 悬疑 治愈',
];

/** 文字类树（推荐/小说共用：男生/女生/出版）。 */
const FQ_TREE_TEXT: FqCategoryLevel1[] = [
  fqLevel1('男生', FQ_MALE_LINES),
  fqLevel1('女生', FQ_FEMALE_LINES),
  fqLevel1('出版', FQ_PUBLISH_LINES),
];

/** 短剧/漫剧番茄源树（男频/女频共用 cjs 官方词表；果子源为 live 面板树）。 */
const FQ_TREE_DRAMA: FqCategoryLevel1[] = [
  fqLevel1('男频', FQ_DRAMA_LINES),
  fqLevel1('女频', FQ_DRAMA_LINES),
];

/** 漫画树（男生/女生，组词仅热门）。 */
const FQ_TREE_MANGA: FqCategoryLevel1[] = [
  fqLevel1('男生', FQ_MANGA_LINES),
  fqLevel1('女生', FQ_MANGA_LINES),
];

/** 听书树（一级仅「默认」，组词用听书分类.txt）。 */
const FQ_TREE_AUDIO: FqCategoryLevel1[] = [
  fqLevel1('默认', FQ_AUDIO_LINES),
];

/** 各频道分类树（索引对齐 HomePage FQ_CHANNELS：推荐/小说/短剧/漫剧/漫画/听书）。 */
export const FQ_CHANNEL_TREES: FqCategoryLevel1[][] = [
  FQ_TREE_TEXT, FQ_TREE_TEXT, FQ_TREE_DRAMA, FQ_TREE_DRAMA, FQ_TREE_MANGA, FQ_TREE_AUDIO,
];

/**
 * 男频词表活取更新（FqCategoryFrontStore 调用）：主题/角色/情节组替换为官方
 * 接口活取组，静态「热门标签」组保留（官方跨维度精选，载荷不含）。
 * 原位更新 FQ_TREE_TEXT[0]：推荐/小说频道共享同一棵树，弹窗与分类流
 * 经 FQ_CHANNEL_TREES 引用自动可见；组非法时保持静态词表不变。
 */
export function fqUpdateMaleLiveGroups(liveGroups: FqCategoryGroup[]): void {
  const fallback: FqCategoryLevel1 = FQ_TREE_TEXT[0];
  if (liveGroups.length === 0) {
    return;
  }
  const groups: FqCategoryGroup[] = fallback.groups.length > 0 ? [fallback.groups[0]] : [];
  for (const group of liveGroups) {
    if (group.categories.length > 0) {
      groups.push(group);
    }
  }
  FQ_TREE_TEXT[0] = new FqCategoryLevel1(fallback.label, groups);
}

/** 频道名（索引对齐 FQ_CHANNEL_TREES / HomePage FQ_CHANNELS，分类弹窗顶部类目 Select 用）。 */
export const FQ_CHANNEL_LABELS: string[] = ['推荐', '小说', '短剧', '漫剧', '漫画', '听书'];

// ---------------------------------------------------------------------------
// 果子源 landpage 筛选面板（live 树：词 id 服务端下发，短剧/漫剧共用结构）
// ---------------------------------------------------------------------------

/** landpage 面板行 type → discovery 查询参数名（即弹窗组键）。 */
const FQ_HG_ROW_PARAMS: Record<string, string> = {
  'category_dim_theme': 'theme',
  'category_dim_role': 'role',
  'category_dim_epoch': 'epoch',
  'sort': 'sort',
  'online_time': 'online_time',
};

/** 果子源弹窗组序（组名固定：主题/设定/背景/推荐/时间）。 */
const FQ_HG_GROUP_ORDER: string[] = ['theme', 'role', 'epoch', 'sort', 'online_time'];
const FQ_HG_GROUP_LABELS: Record<string, string> = {
  'theme': '主题', 'role': '设定', 'epoch': '背景', 'sort': '推荐', 'online_time': '时间',
};

/** 果子源一级固定两项（landpage gender 维度）：男频 id=1 / 女频 id=0（实测面板）。 */
const FQ_HG_GENDER_IDS: string[] = ['1', '0'];

/** 面板新鲜窗口：与 rust landpage 页缓存一致（5 分钟内弹窗不重探）。 */
const FQ_HG_PANEL_FRESH_MS: number = 5 * 60 * 1000;

/** 果子源一个面板组：discovery 参数名 + 词表 + 平行词 id 表。 */
class FqHgPanelGroup {
  readonly param: string;
  readonly names: string[];
  readonly ids: string[];

  constructor(param: string, names: string[], ids: string[]) {
    this.param = param;
    this.names = names;
    this.ids = ids;
  }
}

/** 果子源一个频道的面板缓存（genre → 组表 + 拉取时刻）。 */
class FqHgPanelEntry {
  readonly groups: FqHgPanelGroup[];
  readonly fetchedAt: number;

  constructor(groups: FqHgPanelGroup[], fetchedAt: number) {
    this.groups = groups;
    this.fetchedAt = fetchedAt;
  }
}

/** 果子源面板缓存（genre：'short_play'/'comic_series'）。 */
const FQ_HG_PANELS: Map<string, FqHgPanelEntry> = new Map<string, FqHgPanelEntry>();

/**
 * landpage 筛选面板回写（分类弹窗探测 / discovery 首页调用）：按
 * FQ_HG_GROUP_ORDER 组序从面板行提取组（词 id 服务端下发，白名单行外
 * 跳过），覆盖该 genre 旧面板。rows 为空保持旧面板不变。
 */
export function fqUpdateHgPanel(genre: string, rows: FqHgPanelRow[]): void {
  if (rows.length === 0) {
    return;
  }
  const groups: FqHgPanelGroup[] = [];
  for (const param of FQ_HG_GROUP_ORDER) {
    let row: FqHgPanelRow | null = null;
    for (const entry of rows) {
      if (FQ_HG_ROW_PARAMS[entry.type] === param) {
        row = entry;
        break;
      }
    }
    if (row === null) {
      continue;
    }
    const names: string[] = [];
    const ids: string[] = [];
    for (const word of row.words) {
      if (word.id.length > 0 && word.name.length > 0) {
        names.push(word.name);
        ids.push(word.id);
      }
    }
    if (names.length > 0) {
      groups.push(new FqHgPanelGroup(param, names, ids));
    }
  }
  if (groups.length === 0) {
    return;
  }
  FQ_HG_PANELS.set(genre, new FqHgPanelEntry(groups, Date.now()));
}

/** 果子源面板是否已就绪（弹窗源可选依据；genre 未探测过 = false）。 */
export function fqHgPanelReady(genre: string): boolean {
  const entry: FqHgPanelEntry | undefined = FQ_HG_PANELS.get(genre);
  return entry !== undefined && entry.groups.length > 0;
}

/** 果子源面板是否新鲜（5 分钟内；弹窗据此决定是否重探）。 */
export function fqHgPanelFresh(genre: string): boolean {
  const entry: FqHgPanelEntry | undefined = FQ_HG_PANELS.get(genre);
  return entry !== undefined && entry.groups.length > 0
    && Date.now() - entry.fetchedAt < FQ_HG_PANEL_FRESH_MS;
}

/** 果子源 live 分类树（弹窗展示用：男频/女频 × 面板组词表；未就绪返回空）。 */
export function fqHgPanelTree(genre: string): FqCategoryLevel1[] {
  const entry: FqHgPanelEntry | undefined = FQ_HG_PANELS.get(genre);
  if (entry === undefined || entry.groups.length === 0) {
    return [];
  }
  const groups: FqCategoryGroup[] = [];
  for (const group of entry.groups) {
    const label: Object | undefined = FQ_HG_GROUP_LABELS[group.param];
    groups.push(new FqCategoryGroup(
      typeof label === 'string' ? label : group.param, group.names));
  }
  return [
    new FqCategoryLevel1('男频', groups),
    new FqCategoryLevel1('女频', groups),
  ];
}

/** 果子源组序 discovery 参数名（groupIndex → theme/role/epoch/sort/online_time）。 */
export function fqHgGroupParams(genre: string): string[] {
  const entry: FqHgPanelEntry | undefined = FQ_HG_PANELS.get(genre);
  if (entry === undefined) {
    return [];
  }
  const params: string[] = [];
  for (const group of entry.groups) {
    params.push(group.param);
  }
  return params;
}

/** 果子源词 → landpage 词 id（groupIndex 组内按词名匹配；未命中空串）。 */
export function fqHgWordId(genre: string, groupIndex: number, name: string): string {
  const entry: FqHgPanelEntry | undefined = FQ_HG_PANELS.get(genre);
  if (entry === null || entry === undefined || groupIndex < 0 || groupIndex >= entry.groups.length) {
    return '';
  }
  const group: FqHgPanelGroup = entry.groups[groupIndex];
  const index: number = group.names.indexOf(name);
  return index >= 0 ? group.ids[index] : '';
}

/** 果子源一级 → landpage gender 词 id（l1Index 0=男频 1=女频）。 */
export function fqHgGenderId(l1Index: number): string {
  return l1Index === 1 ? FQ_HG_GENDER_IDS[1] : FQ_HG_GENDER_IDS[0];
}
