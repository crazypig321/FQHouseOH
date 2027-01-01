/**
 * store 数据版本总线：store 数据变更后版本号自增，
 * 页面（@ComponentV2）持单例为状态变量后用 @Monitor 监听版本路径，
 * 实现跨页实时刷新（替代 aboutToAppear 一次性加载）。
 */
@ObservedV2
export class FqStoreBus {
  /** 书架数据版本（FqShelfStore 每次变更 +1）。 */
  @Trace shelfVersion: number = 0;
  /** 浏览历史数据版本（FqBrowseStore 每次变更 +1）。 */
  @Trace browseVersion: number = 0;
  /** 章节缓存数据版本（FqChapterCacheStore 每次变更 +1）。 */
  @Trace chapterCacheVersion: number = 0;
  /** 剧集缓存数据版本（FqDramaCacheStore 每次变更 +1）。 */
  @Trace dramaCacheVersion: number = 0;
  /** 听书音频缓存数据版本（FqAudioCacheStore 每次变更 +1）。 */
  @Trace audioCacheVersion: number = 0;
  /** 漫画缓存数据版本（FqComicCacheStore 每次变更 +1）。 */
  @Trace comicCacheVersion: number = 0;
  /** 已看剧集/续播进度数据版本（FqWatchedStore 每次变更 +1）。 */
  @Trace watchedVersion: number = 0;
  /** 阅读进度版本（FqReaderStore.saveProgress 整书百分比变化、阅读/漫画页退出 +1；
   *  驱动书架角标与「最近观看」排序实时刷新）。 */
  @Trace readerProgressVersion: number = 0;
  /** 最近一次阅读进度变化的书籍 id（随 readerProgressVersion 一并写入，供书架定向更新消费；
   *  '' = 无载荷，书架收到空载荷回退全量刷新）。 */
  @Trace readerProgressBookId: string = '';
  /** 听书记录数据版本（FqAudioHistory.put 每次变更 +1）。 */
  @Trace listenVersion: number = 0;
  /** 书架分组数据版本（FqShelfGroupStore 每次变更 +1）。 */
  @Trace shelfGroupVersion: number = 0;
  /** TTS 引擎列表数据版本（FqTtsEngineStore 每次变更 +1）。 */
  @Trace ttsEngineVersion: number = 0;
  /** 分角色朗读方案数据版本（FqVoiceCastStore 每次变更 +1）。 */
  @Trace voiceCastVersion: number = 0;
  /** 本书角色画像版本（FqVoiceBookRoleStore 变更 +1；识别/编辑/删除后刷新角色页与听书页入口）。 */
  @Trace bookRoleVersion: number = 0;
  /** Legado 书源库数据版本（FqLegadoSourcesStore 每次变更 +1）。 */
  @Trace legadoSourceVersion: number = 0;
  /** 分角色朗读 AI 规则仓库版本（规则增删改/全局或按书覆盖变更 +1）。 */
  @Trace voiceAiRuleVersion: number = 0;
  /** Legado 书源页点击书源预选发现页书源事件版本（每次点击 +1；发现页据此消费 pendingSourceUrl 并切换）。 */
  @Trace legadoExploreSelectVersion: number = 0;
  /** Legado 书源书架收藏数据版本（FqLegadoShelfStore 每次变更 +1）。 */
  @Trace legadoShelfVersion: number = 0;
  /** 阅读正文替换规则版本（FqReplaceRules 每次变更 +1；阅读页据此重排版当前章）。 */
  @Trace replaceRuleVersion: number = 0;
  /** 阅读自定义主题版本（阅读主题管理页新建/编辑/删除后 +1；阅读页据此同步本地主题列表）。 */
  @Trace readerThemeVersion: number = 0;
}

export const fqStoreBus: FqStoreBus = new FqStoreBus();
