/**
 * 公共页面装配（对齐 musicfreeOH AppPages 模式）：
 * - MainTabPagesBuilder：主 TabContent（首页/书架/我的/设置）
 * - PageMapBuilder：二级路由页（Navigation.navDestination 单 builder 页表）
 */

import { ROUTE_DETAIL, ROUTE_RANK, ROUTE_READER2, ROUTE_SEARCH, ROUTE_AUTHOR, ROUTE_LISTEN, ROUTE_PLAYER, ROUTE_COMIC, ROUTE_LISTEN_VIDEO, ROUTE_ABOUT, ROUTE_CACHED_BOOKS, ROUTE_CACHED_DRAMAS, ROUTE_CACHED_AUDIO, ROUTE_CACHED_COMICS, ROUTE_CACHE_MANAGE, ROUTE_LOGS, ROUTE_BACKUP, ROUTE_WEBDAV, ROUTE_FANQIE_IMPORT, ROUTE_HONGGUO_IMPORT, ROUTE_TTS_SETTINGS, ROUTE_TTS_ENGINES, ROUTE_VOICE_CASTS, ROUTE_LLM_MODEL, ROUTE_API_SERVICE, ROUTE_DEEPSEEK_PROXY, ROUTE_PROFILE, ROUTE_SETTINGS, ROUTE_TIPS, ROUTE_LEGADO_SOURCES, ROUTE_LEGADO_EXPLORE, ROUTE_LEGADO_LOGIN, ROUTE_REPLACE_RULES, ROUTE_READER_THEMES, ROUTE_BOOK_ROLES, ROUTE_VOICE_AI_RULES } from '../model/FqNavModels';
import { MENU_CONFIG, MenuItem, tabBarSymbolOf, fqVisibleTabIndexes, fqIsDramaDarkSurfaceActive } from '../model/FqTabsModels';
import { HomePage } from '../pages/HomePage';
import { ShelfPage } from '../pages/ShelfPage';
import { ProfilePage } from '../pages/ProfilePage';
import { SearchPage } from '../pages/sub/SearchPage';
import { DetailPage } from '../pages/sub/DetailPage';
import { RankPage } from '../pages/sub/RankPage';
import { AuthorPage } from '../pages/sub/AuthorPage';
import { ReaderPage } from '../pages/sub/ReaderPage';
import { ComicPage } from '../pages/sub/ComicPage';
import { ListenPage } from '../pages/sub/ListenPage';
import { ListenVideoPage } from '../pages/sub/ListenVideoPage';
import { PlayerPage } from '../pages/sub/PlayerPage';
import { DramaPage } from '../pages/DramaPage';
import { LegadoExplorePage } from '../pages/LegadoExplorePage';
import { SettingsPage } from '../pages/SettingsPage';
import { AboutPage } from '../pages/sub/AboutPage';
import { CachedBooksPage } from '../pages/sub/CachedBooksPage';
import { CachedDramasPage } from '../pages/sub/CachedDramasPage';
import { CachedAudioPage } from '../pages/sub/CachedAudioPage';
import { CachedComicsPage } from '../pages/sub/CachedComicsPage';
import { CacheManagePage } from '../pages/sub/CacheManagePage';
import { LogsPage } from '../pages/sub/LogsPage';
import { BackupPage } from '../pages/sub/BackupPage';
import { WebdavPage } from '../pages/sub/WebdavPage';
import { FanqieImportPage } from '../pages/sub/FanqieImportPage';
import { HongguoImportPage } from '../pages/sub/HongguoImportPage';
import { TtsSettingsPage } from '../pages/sub/TtsSettingsPage';
import { TtsEnginesPage } from '../pages/sub/TtsEnginesPage';
import { VoiceCastsPage } from '../pages/sub/VoiceCastsPage';
import { LlmModelPage } from '../pages/sub/LlmModelPage';
import { ApiServicePage } from '../pages/sub/ApiServicePage';
import { DeepSeekProxyPage } from '../pages/sub/DeepSeekProxyPage';
import { TipsPage } from '../pages/sub/TipsPage';
import { LegadoSourcesPage } from '../pages/sub/LegadoSourcesPage';
import { LegadoLoginPage } from '../pages/sub/LegadoLoginPage';
import { ReplaceRulesPage } from '../pages/sub/ReplaceRulesPage';
import { ReaderThemesPage } from '../pages/sub/ReaderThemesPage';
import { BookRolesPage } from '../pages/sub/BookRolesPage';
import { VoiceAiRulesPage } from '../pages/sub/VoiceAiRulesPage';
import { appState } from '../entryability/AppState';

function tabBarOf(item: MenuItem): BottomTabBarStyle {
  const style: BottomTabBarStyle = new BottomTabBarStyle(tabBarSymbolOf(item), item.label);
  // 仅短剧「推荐」黑底视频流时未选中文字用浅色，其余频道与主 Tab 跟随系统深浅色
  if (fqIsDramaDarkSurfaceActive()) {
    style.labelStyle({ unselectedColor: '#99FFFFFF', selectedColor: appState.accentColor });
  } else {
    style.labelStyle({ selectedColor: appState.accentColor });
  }
  return style;
}

/** 主页面 TabContent 装配（按「我的、设置页面显示样式」过滤可见 Tab；ForEach 键为逻辑下标） */
@Builder
export function MainTabPagesBuilder() {
  ForEach(fqVisibleTabIndexes(appState.mineSettingsStyle), (logicalIndex: number) => {
    TabContent() {
      if (logicalIndex === 0) {
        HomePage()
      } else if (logicalIndex === 1) {
        DramaPage()
      } else if (logicalIndex === 2) {
        ShelfPage()
      } else if (logicalIndex === 3) {
        ProfilePage({ isTab: true })
      } else if (logicalIndex === 5) {
        LegadoExplorePage()
      } else {
        SettingsPage({ isTab: true })
      }
    }
    .tabBar(tabBarOf(MENU_CONFIG[logicalIndex]))

  }, (logicalIndex: number) => `tab_${logicalIndex}`)
}

/** 二级路由页装配（由 Navigation.navDestination 调用） */
@Builder
export function PageMapBuilder(name: string) {
  if (name === ROUTE_SEARCH) {
    SearchPage()
  } else if (name === ROUTE_DETAIL) {
    DetailPage()
  } else if (name === ROUTE_RANK) {
    RankPage()
  } else if (name === ROUTE_AUTHOR) {
    AuthorPage()
  } else if (name === ROUTE_READER2) {
    ReaderPage()
  } else if (name === ROUTE_COMIC) {
    ComicPage()
  } else if (name === ROUTE_LISTEN) {
    ListenPage()
  } else if (name === ROUTE_PLAYER) {
    PlayerPage()
  } else if (name === ROUTE_LISTEN_VIDEO) {
    ListenVideoPage()
  } else if (name === ROUTE_ABOUT) {
    AboutPage()
  } else if (name === ROUTE_CACHED_BOOKS) {
    CachedBooksPage()
  } else if (name === ROUTE_CACHED_DRAMAS) {
    CachedDramasPage()
  } else if (name === ROUTE_CACHED_AUDIO) {
    CachedAudioPage()
  } else if (name === ROUTE_CACHED_COMICS) {
    CachedComicsPage()
  } else if (name === ROUTE_CACHE_MANAGE) {
    CacheManagePage()
  } else if (name === ROUTE_LOGS) {
    LogsPage()
  } else if (name === ROUTE_BACKUP) {
    BackupPage()
  } else if (name === ROUTE_WEBDAV) {
    WebdavPage()
  } else if (name === ROUTE_FANQIE_IMPORT) {
    FanqieImportPage()
  } else if (name === ROUTE_HONGGUO_IMPORT) {
    HongguoImportPage()
  } else if (name === ROUTE_TTS_SETTINGS) {
    TtsSettingsPage()
  } else if (name === ROUTE_TTS_ENGINES) {
    TtsEnginesPage()
  } else if (name === ROUTE_VOICE_CASTS) {
    VoiceCastsPage()
  } else if (name === ROUTE_LLM_MODEL) {
    LlmModelPage()
  } else if (name === ROUTE_API_SERVICE) {
    ApiServicePage()
  } else if (name === ROUTE_DEEPSEEK_PROXY) {
    DeepSeekProxyPage()
  } else if (name === ROUTE_TIPS) {
    TipsPage()
  } else if (name === ROUTE_LEGADO_SOURCES) {
    LegadoSourcesPage()
  } else if (name === ROUTE_LEGADO_EXPLORE) {
    // 「发现页签」未开启时书源管理页点击书源路由直达发现页（预选书源复用 LegadoExploreTabParams）
    LegadoExplorePage({ fromRoute: true })
  } else if (name === ROUTE_LEGADO_LOGIN) {
    LegadoLoginPage()
  } else if (name === ROUTE_REPLACE_RULES) {
    ReplaceRulesPage()
  } else if (name === ROUTE_READER_THEMES) {
    ReaderThemesPage()
  } else if (name === ROUTE_BOOK_ROLES) {
    BookRolesPage()
  } else if (name === ROUTE_VOICE_AI_RULES) {
    VoiceAiRulesPage()
  } else if (name === ROUTE_PROFILE) {
    ProfilePage({ isTab: false })
  } else if (name === ROUTE_SETTINGS) {
    SettingsPage({ isTab: false })
  }
}
