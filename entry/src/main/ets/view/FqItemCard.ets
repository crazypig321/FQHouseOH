/**
 * 内容卡片：封面 + 标题 + 元信息行。
 */

import { FqBackend } from '../core/FqBackend';
import { FqMediaItem, fqEmptyMediaItem } from '../model/FqModels';
import { appState } from '../entryability/AppState';
import { FqColorUtils } from '../utils/FqColorUtils';

@ComponentV2
export struct FqItemCard {
  @Param item: FqMediaItem = fqEmptyMediaItem();
  @Param topPadding: Length = 10
  @Param onItemClick: (item: FqMediaItem) => void = (item: FqMediaItem): void => {
  };

  build() {
    Row({ space: 12 }) {
      if (this.item.cover.length > 0) {
        Image(FqBackend.get().resourceUrl(this.item.cover))
          .width(78)
          .height(104)
          .borderRadius(8)
          .objectFit(ImageFit.Cover)
          .backgroundColor($r('sys.color.comp_background_secondary'))
          .autoResize(true)
          .draggable(false)
      } else {
        Column()
          .width(78)
          .height(104)
          .borderRadius(8)
          .backgroundColor($r('sys.color.comp_background_secondary'))
      }
      Column({ space: 6 }) {
        Text(this.item.title)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 8 }) {
          if (this.item.score > 0) {
            Text(this.scoreLabel())
              .fontSize(12)
              .fontColor('#FFA000')
          }
          ForEach(this.badgeTags(), (tag: string) => {
            Text(tag)
              .fontSize(11)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(4)
              .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.1))
          }, (tag: string): string => tag)

          if (this.item.ep.length > 0) {
            Text(this.item.ep)
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
          }
        }
        if (this.item.author.length > 0) {
          Text(this.item.author)
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (this.item.intro.length > 0) {
          Text(this.item.intro)
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .padding({ left: 16, right: 16, top: this.topPadding, bottom: this.topPadding })
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .onClick(() => this.onItemClick(this.item))
  }

  private scoreLabel(): string {
    return `${this.item.score.toFixed(1)}分`;
  }

  /** badge 拆分为独立标签词（逗号/顿号分隔，最多 4 个，一标签一底色不连块）。 */
  private badgeTags(): string[] {
    const tags: string[] = [];
    const parts: string[] = this.item.badge.replace(/，/g, ',').replace(/、/g, ',').split(',');
    for (const part of parts) {
      const tag: string = part.trim();
      if (tag.length > 0 && tags.length < 4) {
        tags.push(tag);
      }
    }
    return tags;
  }
}
