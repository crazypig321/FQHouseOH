import { appState } from '../../entryability/AppState';
import { FqReaderSettingsHandler, fqReaderSettingsBus } from '../../core/FqReaderSettingsBus';
import { FqReaderStore } from '../../core/FqReaderStore';
import { fqEffectiveReaderTheme, ReaderSettingsDialogContent } from './ReaderSettingsDialogContent';

/**
 * 「阅读设置」弹窗宿主：把阅读设置总线 / 全局翻页偏好 / 设置处理器统一装配进
 * ReaderSettingsDialogContent，Index 只需挂载 ReaderSettingsDialog()。
 */
@ComponentV2
export struct ReaderSettingsDialog {
  build() {
    ReaderSettingsDialogContent({
      fontSize: fqReaderSettingsBus.fontSize,
      lineHeight: fqReaderSettingsBus.lineHeight,
      themeIndex: fqReaderSettingsBus.themeIndex,
      flipIndex: fqReaderSettingsBus.flipIndex,
      columnMode: fqReaderSettingsBus.columnMode,
      fontIndex: fqReaderSettingsBus.fontIndex,
      showParagraphComment: fqReaderSettingsBus.showParagraphComment,
      paragraphCommentColor: fqReaderSettingsBus.paragraphCommentColor,
      paragraphCommentStyle: fqReaderSettingsBus.paragraphCommentStyle,
      dialogueHighlightColor: fqReaderSettingsBus.dialogueHighlightColor,
      dialogueBgOn: fqReaderSettingsBus.dialogueBgOn,
      dialogueUnderlineOn: fqReaderSettingsBus.dialogueUnderlineOn,
      dialogueFontColorOn: fqReaderSettingsBus.dialogueFontColorOn,
      dialogueUnderlineStyle: fqReaderSettingsBus.dialogueUnderlineStyle,
      volumeKeyPaging: appState.volumeKeyPaging,
      autoPageTurn: fqReaderSettingsBus.autoPageTurn,
      autoPageTurnSeconds: fqReaderSettingsBus.autoPageTurnSeconds,
      tapPagingMode: appState.tapPagingMode,
      customThemes: fqReaderSettingsBus.customThemes,
      customThemeId: fqReaderSettingsBus.customThemeId,
      customFonts: fqReaderSettingsBus.customFonts,
      customFontId: fqReaderSettingsBus.customFontId,
      systemFontFamily: fqReaderSettingsBus.systemFontFamily,
      headerOffsetVp: fqReaderSettingsBus.headerOffsetVp,
      footerOffsetVp: fqReaderSettingsBus.footerOffsetVp,
      sideAvoidVp: fqReaderSettingsBus.sideAvoidVp,
      followThemeBg: fqEffectiveReaderTheme(fqReaderSettingsBus.themeIndex, appState.isDark).background,
      followThemeFont: fqEffectiveReaderTheme(fqReaderSettingsBus.themeIndex, appState.isDark).fontColor,
      fontSizeChange: (delta: number): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.changeFontSize(delta);
        }
      },
      lineHeightChange: (delta: number): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.changeLineHeight(delta);
        }
      },
      themeChange: (index: number): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.changeTheme(index);
        }
      },
      fontChange: (index: number): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.changeFont(index);
        }
      },
      flipChange: (index: number): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.changeFlip(index);
        }
      },
      columnModeChange: (mode: number): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.changeColumnMode(mode);
        }
      },
      showParagraphCommentChange: (on: boolean): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.changeShowParagraphComment(on);
        }
      },
      dialogueHighlightColorChange: (color: string): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.changeDialogueHighlightColor(color);
        }
      },
      dialogueFormsChange: (bgOn: boolean, underlineOn: boolean, fontColorOn: boolean): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.changeDialogueForms(bgOn, underlineOn, fontColorOn);
        }
      },
      dialogueUnderlineStyleChange: (style: number): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.changeDialogueUnderlineStyle(style);
        }
      },
      pageLayoutChange: (headerOffsetVp: number, footerOffsetVp: number, sideAvoidVp: number): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.changePageLayoutOffsets(headerOffsetVp, footerOffsetVp, sideAvoidVp);
        }
      },
      volumeKeyPagingChange: (on: boolean): void => {
        FqReaderStore.saveVolumeKeyPaging(on);
      },
      tapPagingModeChange: (mode: number): void => {
        FqReaderStore.saveTapPagingMode(mode);
      },
      addCustomThemeChange: (): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.pickCustomTheme();
        }
      },
      selectCustomThemeChange: (id: string): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.selectCustomTheme(id);
        }
      },
      editCustomThemeChange: (id: string): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.editCustomTheme(id);
        }
      },
      addCustomFontChange: (): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.pickCustomFont();
        }
      },
      selectCustomFontChange: (id: string): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.selectCustomFont(id);
        }
      },
      selectSystemFontChange: (family: string): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.selectSystemFont(family);
        }
      },
      removeCustomFontChange: (id: string): void => {
        const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
        if (handler !== null) {
          handler.removeCustomFont(id);
        }
      },
    })
  }
}
