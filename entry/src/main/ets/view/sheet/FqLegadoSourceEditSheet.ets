/**
 * 书源可视化编辑半模态（书源管理页长按「编辑书源」）：
 * 常用字段分组表单（基础信息 / 请求头 / 搜索规则 / 详情规则 / 目录规则 / 正文规则），
 * 保存时回写原书源 JSON，未知字段与嵌套规则原样保留。
 * 视觉对齐项目设置页卡片体系（comp_background_list_card + 分区标题 + 行内分割线）。
 * 地址（bookSourceUrl）只读展示：修改地址会与书架/历史/收藏记录脱钩。
 */

import { fqAsRecord, fqParseObject, fqStr } from '../../core/FqJson';
import { appState } from '../../entryability/AppState';
import { CommonSheet } from './CommonSheet';

/** 书源类型选项（对齐 Legado：0 文本 / 1 音频 / 2 漫画 / 3 文件·视频）。 */
const FQ_EDIT_TYPE_LABELS: string[] = ['文本', '音频', '漫画', '视频'];

@ComponentV2
export struct FqLegadoSourceEditSheet {
  /** 原始书源 JSON（进入时解析，保存时在其基础上改字段）。 */
  @Param sourceJson: string = '';
  /** 保存回调（回传新 JSON）。 */
  @Param onSave: (json: string) => void = (_json: string): void => {
  };
  /** 取消回调。 */
  @Param onCancel: () => void = (): void => {
  };

  // 基础信息
  @Local editName: string = '';
  @Local editGroup: string = '';
  @Local editComment: string = '';
  @Local editType: number = 0;
  @Local sourceUrlText: string = '';
  // 请求头 / 登录
  @Local editHeader: string = '';
  @Local editLoginUrl: string = '';
  // 搜索规则
  @Local editSearchUrl: string = '';
  @Local editSearchList: string = '';
  @Local editSearchName: string = '';
  @Local editSearchAuthor: string = '';
  @Local editSearchBookUrl: string = '';
  @Local editSearchCover: string = '';
  @Local editSearchIntro: string = '';
  @Local editSearchLastChapter: string = '';
  // 详情规则
  @Local editInfoCover: string = '';
  @Local editInfoIntro: string = '';
  @Local editInfoTocUrl: string = '';
  @Local editInfoLastChapter: string = '';
  // 目录规则
  @Local editTocList: string = '';
  @Local editTocName: string = '';
  @Local editTocUrl: string = '';
  // 正文规则
  @Local editContent: string = '';
  @Local editContentNext: string = '';

  aboutToAppear(): void {
    const rec: Record<string, Object> | null = fqParseObject(this.sourceJson);
    if (rec === null) {
      return;
    }
    this.editName = fqStr(rec, 'bookSourceName');
    this.editGroup = fqStr(rec, 'bookSourceGroup');
    this.editComment = fqStr(rec, 'bookSourceComment');
    this.sourceUrlText = fqStr(rec, 'bookSourceUrl');
    const type: Object | undefined = rec['bookSourceType'];
    this.editType = typeof type === 'number' && type >= 0 && type <= 3 ? Math.trunc(type) : 0;
    this.editHeader = fqStr(rec, 'header');
    this.editLoginUrl = fqStr(rec, 'loginUrl');
    this.editSearchUrl = fqStr(rec, 'searchUrl');
    const search: Record<string, Object> | null = fqAsRecord(rec['ruleSearch']);
    if (search !== null) {
      this.editSearchList = fqStr(search, 'bookList');
      this.editSearchName = fqStr(search, 'name');
      this.editSearchAuthor = fqStr(search, 'author');
      this.editSearchBookUrl = fqStr(search, 'bookUrl');
      this.editSearchCover = fqStr(search, 'coverUrl');
      this.editSearchIntro = fqStr(search, 'intro');
      this.editSearchLastChapter = fqStr(search, 'lastChapter');
    }
    const info: Record<string, Object> | null = fqAsRecord(rec['ruleBookInfo']);
    if (info !== null) {
      this.editInfoCover = fqStr(info, 'coverUrl');
      this.editInfoIntro = fqStr(info, 'intro');
      this.editInfoTocUrl = fqStr(info, 'tocUrl');
      this.editInfoLastChapter = fqStr(info, 'lastChapter');
    }
    const toc: Record<string, Object> | null = fqAsRecord(rec['ruleToc']);
    if (toc !== null) {
      this.editTocList = fqStr(toc, 'chapterList');
      this.editTocName = fqStr(toc, 'chapterName');
      this.editTocUrl = fqStr(toc, 'chapterUrl');
    }
    const content: Record<string, Object> | null = fqAsRecord(rec['ruleContent']);
    if (content !== null) {
      this.editContent = fqStr(content, 'content');
      this.editContentNext = fqStr(content, 'nextContentUrl');
    }
  }

  build() {
    CommonSheet({
      sheetTitle: '编辑书源',
      sheetSubtitle: '常用字段可视化编辑，未知字段原样保留',
      showClose: true,
      closeClick: (): void => {
        this.onCancel();
      },
    }) {
      Column({ space: 12 }) {
        List({ space: 14 }) {
          ListItem() {
            this.BasicSection()
          }
          ListItem() {
            this.HeaderSection()
          }
          ListItem() {
            this.SearchSection()
          }
          ListItem() {
            this.InfoSection()
          }
          ListItem() {
            this.TocSection()
          }
          ListItem() {
            this.ContentSection()
          }
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .padding({ left: 16, right: 16 })

        // 底部操作区（与设置/表单页一致的胶囊按钮）
        Row({ space: 10 }) {
          Button('取消')
            .layoutWeight(1)
            .height(42)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .borderRadius(21)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
            .fontColor($r('sys.color.font_primary'))
            .onClick((): void => {
              this.onCancel();
            })
          Button('保存')
            .layoutWeight(1)
            .height(42)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .borderRadius(21)
            .backgroundColor(appState.accentColor)
            .fontColor(Color.White)
            .onClick((): void => {
              this.save();
            })
        }
        .width('100%')
        .padding({
          left: 16,
          right: 16,
          top: 4,
          bottom: appState.bottomRect > 0 ? appState.bottomRect : 16,
        })
      }
      .width('100%')
      .height('100%')
    }
  }

  /** 基础信息分区。 */
  @Builder
  private BasicSection() {
    Column({ space: 8 }) {
      this.SectionHeader('基础信息')
      Column() {
        this.FieldRow('名称', this.editName, '书源名称', (value: string): void => {
          this.editName = value;
        })
        this.RowDivider()
        this.FieldRow('分组', this.editGroup, '多个分组用英文逗号分隔', (value: string): void => {
          this.editGroup = value;
        })
        this.RowDivider()
        this.TypeRow()
        this.RowDivider()
        this.ReadonlyRow('地址', this.sourceUrlText)
        this.RowDivider()
        this.FieldRow('评论', this.editComment, '书源备注（可空）', (value: string): void => {
          this.editComment = value;
        })
      }
      .width('100%')
      .borderRadius(16)
      .backgroundColor($r('sys.color.comp_background_list_card'))
      .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    }
    .width('100%')
  }

  /** 请求头与登录分区。 */
  @Builder
  private HeaderSection() {
    Column({ space: 8 }) {
      this.SectionHeader('请求头与登录')
      Column() {
        this.MultilineRow('请求头', this.editHeader, 'JSON 或每行 Key: Value', 78, (value: string): void => {
          this.editHeader = value;
        })
        this.RowDivider()
        this.FieldRow('登录地址', this.editLoginUrl, '登录页地址（可空）', (value: string): void => {
          this.editLoginUrl = value;
        })
      }
      .width('100%')
      .borderRadius(16)
      .backgroundColor($r('sys.color.comp_background_list_card'))
      .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    }
    .width('100%')
  }

  /** 搜索规则分区。 */
  @Builder
  private SearchSection() {
    Column({ space: 8 }) {
      this.SectionHeader('搜索规则')
      Column() {
        this.FieldRow('搜索地址', this.editSearchUrl, 'searchUrl', (value: string): void => {
          this.editSearchUrl = value;
        })
        this.RowDivider()
        this.FieldRow('列表', this.editSearchList, 'ruleSearch.bookList', (value: string): void => {
          this.editSearchList = value;
        })
        this.RowDivider()
        this.FieldRow('书名', this.editSearchName, 'ruleSearch.name', (value: string): void => {
          this.editSearchName = value;
        })
        this.RowDivider()
        this.FieldRow('作者', this.editSearchAuthor, 'ruleSearch.author', (value: string): void => {
          this.editSearchAuthor = value;
        })
        this.RowDivider()
        this.FieldRow('详情页', this.editSearchBookUrl, 'ruleSearch.bookUrl', (value: string): void => {
          this.editSearchBookUrl = value;
        })
        this.RowDivider()
        this.FieldRow('封面', this.editSearchCover, 'ruleSearch.coverUrl', (value: string): void => {
          this.editSearchCover = value;
        })
        this.RowDivider()
        this.FieldRow('简介', this.editSearchIntro, 'ruleSearch.intro', (value: string): void => {
          this.editSearchIntro = value;
        })
        this.RowDivider()
        this.FieldRow('最新章', this.editSearchLastChapter, 'ruleSearch.lastChapter', (value: string): void => {
          this.editSearchLastChapter = value;
        })
      }
      .width('100%')
      .borderRadius(16)
      .backgroundColor($r('sys.color.comp_background_list_card'))
      .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    }
    .width('100%')
  }

  /** 详情规则分区。 */
  @Builder
  private InfoSection() {
    Column({ space: 8 }) {
      this.SectionHeader('详情规则')
      Column() {
        this.FieldRow('封面', this.editInfoCover, 'ruleBookInfo.coverUrl', (value: string): void => {
          this.editInfoCover = value;
        })
        this.RowDivider()
        this.FieldRow('简介', this.editInfoIntro, 'ruleBookInfo.intro', (value: string): void => {
          this.editInfoIntro = value;
        })
        this.RowDivider()
        this.FieldRow('目录地址', this.editInfoTocUrl, 'ruleBookInfo.tocUrl', (value: string): void => {
          this.editInfoTocUrl = value;
        })
        this.RowDivider()
        this.FieldRow('最新章', this.editInfoLastChapter, 'ruleBookInfo.lastChapter', (value: string): void => {
          this.editInfoLastChapter = value;
        })
      }
      .width('100%')
      .borderRadius(16)
      .backgroundColor($r('sys.color.comp_background_list_card'))
      .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    }
    .width('100%')
  }

  /** 目录规则分区。 */
  @Builder
  private TocSection() {
    Column({ space: 8 }) {
      this.SectionHeader('目录规则')
      Column() {
        this.FieldRow('列表', this.editTocList, 'ruleToc.chapterList', (value: string): void => {
          this.editTocList = value;
        })
        this.RowDivider()
        this.FieldRow('章节名', this.editTocName, 'ruleToc.chapterName', (value: string): void => {
          this.editTocName = value;
        })
        this.RowDivider()
        this.FieldRow('章节地址', this.editTocUrl, 'ruleToc.chapterUrl', (value: string): void => {
          this.editTocUrl = value;
        })
      }
      .width('100%')
      .borderRadius(16)
      .backgroundColor($r('sys.color.comp_background_list_card'))
      .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    }
    .width('100%')
  }

  /** 正文规则分区。 */
  @Builder
  private ContentSection() {
    Column({ space: 8 }) {
      this.SectionHeader('正文规则')
      Column() {
        this.MultilineRow('正文', this.editContent, 'ruleContent.content', 96, (value: string): void => {
          this.editContent = value;
        })
        this.RowDivider()
        this.FieldRow('下一页', this.editContentNext, 'ruleContent.nextContentUrl', (value: string): void => {
          this.editContentNext = value;
        })
      }
      .width('100%')
      .borderRadius(16)
      .backgroundColor($r('sys.color.comp_background_list_card'))
      .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    }
    .width('100%')
  }

  /** 分区标题（对齐设置页：主题色竖条 + 加粗标题）。 */
  @Builder
  private SectionHeader(title: string) {
    Row({ space: 8 }) {
      Column()
        .width(3.5)
        .height(15)
        .borderRadius(2)
        .backgroundColor(appState.accentColor)
      Text(title)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
    }
    .width('100%')
    .padding({ left: 4 })
  }

  /** 行内分割线（对齐 WebDAV 备份配置卡：0.6 细线，左右 14）。 */
  @Builder
  private RowDivider() {
    Divider()
      .strokeWidth(0.6)
      .color($r('sys.color.comp_divider'))
      .margin({ left: 14, right: 14 })
  }

  /** 单行输入（WebDAV 配置行同款：标签 80 + 输入框，行高 56）。 */
  @Builder
  private FieldRow(label: string, value: string, hint: string, onChange: (value: string) => void) {
    Row({ space: 12 }) {
      Text(label)
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .width(80)
      TextInput({ text: value, placeholder: hint })
        .layoutWeight(1)
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .borderRadius(10)
        .onChange((input: string): void => {
          onChange(input);
        })
    }
    .width('100%')
    .height(56)
    .padding({ left: 14, right: 14 })
    .alignItems(VerticalAlign.Center)
  }

  /** 多行输入（标签在上，文本域在下；文本域圆角与单行输入一致）。 */
  @Builder
  private MultilineRow(label: string, value: string, hint: string, areaHeight: number,
    onChange: (value: string) => void) {
    Column({ space: 6 }) {
      Text(label)
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
      TextArea({ text: value, placeholder: hint })
        .width('100%')
        .height(areaHeight)
        .fontSize(13)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .borderRadius(10)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
  }

  /** 只读行（书源地址，行高与输入行一致）。 */
  @Builder
  private ReadonlyRow(label: string, value: string) {
    Row({ space: 12 }) {
      Text(label)
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .width(80)
      Text(value.length > 0 ? value : '（未填写）')
        .layoutWeight(1)
        .fontSize(13)
        .fontColor($r('sys.color.font_tertiary'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(56)
    .padding({ left: 14, right: 14 })
    .alignItems(VerticalAlign.Center)
  }

  /** 书源类型选择（文本/音频/漫画/视频，分段胶囊）。 */
  @Builder
  private TypeRow() {
    Row({ space: 12 }) {
      Text('类型')
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .width(80)
      Row({ space: 6 }) {
        ForEach(FQ_EDIT_TYPE_LABELS, (label: string, index: number) => {
          Text(label)
            .fontSize(12)
            .fontWeight(this.editType === index ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.editType === index ? Color.White : $r('sys.color.font_primary'))
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .borderRadius(13)
            .backgroundColor(this.editType === index
              ? appState.accentColor : $r('sys.color.comp_background_tertiary'))
            .onClick((): void => {
              this.editType = index;
            })
        }, (label: string): string => label)
      }
      .layoutWeight(1)
    }
    .width('100%')
    .height(56)
    .padding({ left: 14, right: 14 })
    .alignItems(VerticalAlign.Center)
  }

  /** 保存：在原 JSON 上回写已编辑字段（空值清理），未知字段保留。 */
  private save(): void {
    const rec: Record<string, Object> | null = fqParseObject(this.sourceJson);
    if (rec === null) {
      return;
    }
    if (this.editName.trim().length === 0) {
      this.toast('书源名称不能为空');
      return;
    }
    rec['bookSourceName'] = this.editName.trim();
    this.putOrDelete(rec, 'bookSourceGroup', this.editGroup.trim());
    this.putOrDelete(rec, 'bookSourceComment', this.editComment.trim());
    rec['bookSourceType'] = this.editType;
    this.putOrDelete(rec, 'header', this.editHeader.trim());
    this.putOrDelete(rec, 'loginUrl', this.editLoginUrl.trim());
    this.putOrDelete(rec, 'searchUrl', this.editSearchUrl.trim());
    const search: Record<string, Object> = this.ruleRecord(rec, 'ruleSearch');
    this.putOrDelete(search, 'bookList', this.editSearchList.trim());
    this.putOrDelete(search, 'name', this.editSearchName.trim());
    this.putOrDelete(search, 'author', this.editSearchAuthor.trim());
    this.putOrDelete(search, 'bookUrl', this.editSearchBookUrl.trim());
    this.putOrDelete(search, 'coverUrl', this.editSearchCover.trim());
    this.putOrDelete(search, 'intro', this.editSearchIntro.trim());
    this.putOrDelete(search, 'lastChapter', this.editSearchLastChapter.trim());
    const info: Record<string, Object> = this.ruleRecord(rec, 'ruleBookInfo');
    this.putOrDelete(info, 'coverUrl', this.editInfoCover.trim());
    this.putOrDelete(info, 'intro', this.editInfoIntro.trim());
    this.putOrDelete(info, 'tocUrl', this.editInfoTocUrl.trim());
    this.putOrDelete(info, 'lastChapter', this.editInfoLastChapter.trim());
    const toc: Record<string, Object> = this.ruleRecord(rec, 'ruleToc');
    this.putOrDelete(toc, 'chapterList', this.editTocList.trim());
    this.putOrDelete(toc, 'chapterName', this.editTocName.trim());
    this.putOrDelete(toc, 'chapterUrl', this.editTocUrl.trim());
    const content: Record<string, Object> = this.ruleRecord(rec, 'ruleContent');
    this.putOrDelete(content, 'content', this.editContent.trim());
    this.putOrDelete(content, 'nextContentUrl', this.editContentNext.trim());
    this.compactRule(rec, 'ruleSearch');
    this.compactRule(rec, 'ruleBookInfo');
    this.compactRule(rec, 'ruleToc');
    this.compactRule(rec, 'ruleContent');
    this.onSave(JSON.stringify(this.compact(rec)));
  }

  /** 取（或创建）规则子对象。 */
  private ruleRecord(rec: Record<string, Object>, key: string): Record<string, Object> {
    const existing: Record<string, Object> | null = fqAsRecord(rec[key]);
    if (existing !== null) {
      return existing;
    }
    const created: Record<string, Object> = {};
    rec[key] = created;
    return created;
  }

  /** 写入字段（空串先占位，保存时由 compact 统一清理）。 */
  private putOrDelete(rec: Record<string, Object>, key: string, value: string): void {
    rec[key] = value;
  }

  /** 清理空字符串键（未知字段与非空值原样保留）。 */
  private compact(rec: Record<string, Object>): Record<string, Object> {
    const out: Record<string, Object> = {};
    for (const key of Object.keys(rec)) {
      const value: Object | undefined = rec[key];
      if (value === undefined) {
        continue;
      }
      if (typeof value === 'string' && value.length === 0) {
        continue;
      }
      out[key] = value;
    }
    return out;
  }

  /** 规则子对象压缩：清理空字段；全空则置空串由顶层 compact 丢弃。 */
  private compactRule(rec: Record<string, Object>, key: string): void {
    const rule: Record<string, Object> | null = fqAsRecord(rec[key]);
    if (rule === null) {
      return;
    }
    const cleaned: Record<string, Object> = this.compact(rule);
    rec[key] = Object.keys(cleaned).length === 0 ? '' : cleaned;
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message, duration: 1600 });
    } catch (error) {
      // 上下文不可用时忽略
    }
  }
}
