/**
 * 内容卡片懒加载数据源（对齐 musicfreeOH MusicDataSource 模式：IDataSource，
 * 供 LazyForEach 使用）。append 走 onDataAdd 增量通知——LazyForEach 只新建
 * 新增项，不重建已渲染项（onDataReloaded 整表通知会让封面重解码、卡片重布局，
 * 滑动中频繁触发会卡顿）；reload/reset 才走 onDataReloaded 整表通知。
 */

import { FqMediaItem } from '../model/FqModels';

export class FqMediaDataSource implements IDataSource {
  private items: FqMediaItem[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): FqMediaItem {
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) === -1) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const index: number = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }

  /** 追加一批数据（接在尾部）：增量 onDataAdd 通知，不重建已渲染项。 */
  append(items: FqMediaItem[]): void {
    if (items.length === 0) {
      return;
    }
    const start: number = this.items.length;
    this.items = this.items.concat(items);
    for (const listener of this.listeners) {
      for (let index = 0; index < items.length; index++) {
        listener.onDataAdd(start + index);
      }
    }
  }

  /** 整体替换（筛选/重排后的重投影）：onDataReloaded 全量通知，LazyForEach 重建。 */
  reload(items: FqMediaItem[]): void {
    this.items = items;
    this.notifyReload();
  }

  /** 清空数据（切换频道/重新搜索/刷新）。 */
  reset(): void {
    this.items = [];
    this.notifyReload();
  }

  private notifyReload(): void {
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }
}
