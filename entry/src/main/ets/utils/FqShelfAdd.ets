/**
 * 加入书架公共入口：统一各页面「加入/移出书架」动作（详情/阅读/漫画/听书/听剧/播放/短剧页）。
 * - 已在书架：直接移出；
 * - 设置开关「加入书架时可选分组」关闭或无自定义分组：直接加入书架（未分组，即「全部」）；
 * - 开关开启且存在分组：弹出公共「加入书架」选分组半模态（FqGroupPickSheet，Index 全局宿主，
 *   不分组 + 全部分组，点选即加入并归组；sheet 内可新建分组，新建后直接归入新组）；取消/关闭不加书。
 * 批量导入（分享书单 / 番茄书架导入）不走此入口，保持直接加入。
 */

import { FqShelfItem, FqShelfStore } from '../core/FqShelfStore';
import { FqShelfGroup, FqShelfGroupStore } from '../core/FqShelfGroupStore';
import { FqAppSettingsStore } from '../core/FqAppSettingsStore';
import { FqGroupLockStore } from '../core/FqGroupLockStore';
import { FqGroupLock } from './FqGroupLock';
import { DialogManager } from './DialogUtils';

/** 加入书架选分组 sheet 全局显隐总线（Index 隐形宿主 bindSheet 绑定）。 */
@ObservedV2
export class FqShelfPickBus {
  @Trace pickVisible: boolean = false;
}
export const fqShelfPickBus: FqShelfPickBus = new FqShelfPickBus();

export class FqShelfAdd {
  /** 待加入的作品（sheet 打开期间暂存，点选/取消后清空）。 */
  private static pendingItem: FqShelfItem | null = null;
  /** 加入完成回调（回传是否加入成功；取消/关闭不触发）。 */
  private static pendingDone: ((added: boolean) => void) | null = null;

  /** 切换书架状态；onDone 回传切换后是否在书架（弹窗取消不触发）。 */
  public static toggle(item: FqShelfItem, onDone: (added: boolean) => void): void {
    if (FqShelfStore.contains(item.id)) {
      FqShelfStore.toggle(item);
      onDone(false);
      return;
    }
    if (!FqAppSettingsStore.isAddShelfPickGroupEnabled() || FqShelfGroupStore.all().length === 0) {
      FqShelfStore.addIfAbsent(item);
      onDone(true);
      return;
    }
    FqShelfAdd.pendingItem = item;
    FqShelfAdd.pendingDone = onDone;
    fqShelfPickBus.pickVisible = true;
  }

  /** sheet 点选分组（'' = 不分组）：加入书架并归入选中分组。 */
  public static pickGroupId(groupId: string): void {
    const item: FqShelfItem | null = FqShelfAdd.pendingItem;
    const done: ((added: boolean) => void) | null = FqShelfAdd.pendingDone;
    FqShelfAdd.resetPending();
    fqShelfPickBus.pickVisible = false;
    if (item === null) {
      return;
    }
    const added: boolean = FqShelfStore.addIfAbsent(item);
    if (added && groupId.length > 0) {
      FqShelfGroupStore.assign([item.id], groupId);
    }
    if (done !== null) {
      done(added);
    }
  }

  /** sheet 内新建分组：创建（命名弹窗内可选加锁）后直接归入新组。 */
  public static createGroupAndPick(): void {
    DialogManager.InputShelfGroupName('新建分组', '', (name: string, locked: boolean): void => {
      const group: FqShelfGroup | null = FqShelfGroupStore.addGroup(name);
      if (group === null) {
        DialogManager.Toast('创建失败：名称重复或已达 50 组上限');
        return;
      }
      if (locked) {
        FqShelfAdd.lockGroupAndPick(group);
        return;
      }
      FqShelfAdd.pickGroupId(group.id);
    }, true);
  }

  /** 取消/关闭选分组 sheet：不加书。 */
  public static cancelPick(): void {
    FqShelfAdd.resetPending();
    fqShelfPickBus.pickVisible = false;
  }

  /** 新建分组勾选加锁：确保验证手段后加锁并归入。 */
  private static lockGroupAndPick(group: FqShelfGroup): void {
    if (FqGroupLock.systemAuthAvailable() || FqGroupLockStore.hasPassword()) {
      FqShelfGroupStore.setLocked(group.id, true);
      FqShelfAdd.pickGroupId(group.id);
      return;
    }
    DialogManager.onDialogClosed = (): void => {
      DialogManager.ShowGroupPassword('设置分组密码', (pwd: string): void => {
        FqGroupLockStore.setPassword(pwd).then((ok: boolean): void => {
          if (!ok) {
            DialogManager.Toast('设置密码失败，分组暂未加锁');
            FqShelfAdd.pickGroupId(group.id);
            return;
          }
          FqShelfGroupStore.setLocked(group.id, true);
          FqShelfAdd.pickGroupId(group.id);
        });
      });
    };
  }

  private static resetPending(): void {
    FqShelfAdd.pendingItem = null;
    FqShelfAdd.pendingDone = null;
  }
}
