/**
 * 评论配图保存到图库（对齐 fqapp #268 CommentImageSaver 思路，鸿蒙适配）：
 * - 下载原始字节直存（不经 PixelMap 重编码，GIF / 动画 WebP 原样保留）；
 * - 魔数嗅探图片格式（gif / png / jpg / webp / bmp），嗅探失败回退 URL 后缀，再回退 jpg；
 * - showAssetsCreationDialog 授权弹窗保存（无需申请相册写权限），用户同意后
 *   原字节写入系统返回的目标 uri，取消/失败静默或 toast 提示；
 * - 结果经主窗口 UIContext toast（同 FqShareKit.toast 模式）。
 */

import { common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { appState } from '../entryability/AppState';

const DOMAIN = 0x0000;

export class FqImageSaver {
  /** 保存网络图片到图库：下载 → 嗅探格式 → 授权弹窗 → 原字节落盘。 */
  public static async saveToGallery(imageUrl: string): Promise<void> {
    if (imageUrl.length === 0 || !imageUrl.startsWith('http')) {
      FqImageSaver.toast('图片地址无效');
      return;
    }
    const client: http.HttpRequest = http.createHttp();
    try {
      const resp: http.HttpResponse = await client.request(imageUrl, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 10000,
        readTimeout: 30000,
      });
      if (resp.responseCode !== 200) {
        FqImageSaver.toast('图片下载失败，请稍后重试');
        return;
      }
      const raw: string | Object | ArrayBuffer = resp.result;
      if (!(raw instanceof ArrayBuffer) || raw.byteLength === 0) {
        FqImageSaver.toast('图片下载失败，请稍后重试');
        return;
      }
      await FqImageSaver.saveBytesToGallery(raw, imageUrl);
    } catch (error) {
      hilog.warn(DOMAIN, 'FqImageSaver', 'image download failed: %{public}s', `${error}`);
      FqImageSaver.toast('图片保存失败，请稍后重试');
    } finally {
      client.destroy();
    }
  }

  /** 原始字节写入图库：缓存文件中转 + 授权弹窗 + 拷贝到目标 uri。 */
  private static async saveBytesToGallery(buffer: ArrayBuffer, imageUrl: string): Promise<void> {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null) {
      return;
    }
    const ext: string = FqImageSaver.sniffExtension(buffer, imageUrl);
    const tempPath: string = `${context.cacheDir}/fq_comment_img_${Date.now()}.${ext}`;
    try {
      const tempFile: fileIo.File = fileIo.openSync(tempPath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(tempFile.fd, buffer);
      } finally {
        fileIo.closeSync(tempFile);
      }
      const helper: photoAccessHelper.PhotoAccessHelper =
        photoAccessHelper.getPhotoAccessHelper(context);
      const creationConfig: photoAccessHelper.PhotoCreationConfig = {
        title: `fq_comment_${Date.now()}`,
        fileNameExtension: ext,
        photoType: photoAccessHelper.PhotoType.IMAGE,
      };
      const targetUris: Array<string> = await helper.showAssetsCreationDialog(
        [fileUri.getUriFromPath(tempPath)], [creationConfig]);
      if (targetUris.length === 0) {
        return; // 用户取消保存
      }
      const destFile: fileIo.File = fileIo.openSync(targetUris[0],
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE);
      try {
        fileIo.copyFileSync(tempPath, destFile.fd);
      } finally {
        fileIo.closeSync(destFile);
      }
      FqImageSaver.toast('已保存到图库');
    } catch (error) {
      hilog.warn(DOMAIN, 'FqImageSaver', 'image save failed: %{public}s', `${error}`);
      FqImageSaver.toast('图片保存失败，请稍后重试');
    } finally {
      try {
        fileIo.unlinkSync(tempPath);
      } catch (_error) {
        // 临时文件清理失败不影响结果
      }
    }
  }

  /** 魔数嗅探图片格式，失败回退 URL 后缀（jpeg 归一为 jpg），再回退 jpg。 */
  private static sniffExtension(buffer: ArrayBuffer, imageUrl: string): string {
    const headLen: number = Math.min(buffer.byteLength, 12);
    if (headLen >= 4) {
      const bytes: Uint8Array = new Uint8Array(buffer, 0, headLen);
      if (bytes[0] === 0x47 && bytes[1] === 0x49 && bytes[2] === 0x46 && bytes[3] === 0x38) {
        return 'gif'; // GIF8
      }
      if (bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4E && bytes[3] === 0x47) {
        return 'png';
      }
      if (headLen >= 3 && bytes[0] === 0xFF && bytes[1] === 0xD8 && bytes[2] === 0xFF) {
        return 'jpg';
      }
      if (headLen >= 12 && bytes[0] === 0x52 && bytes[1] === 0x49 && bytes[2] === 0x46 && bytes[3] === 0x46 &&
        bytes[8] === 0x57 && bytes[9] === 0x45 && bytes[10] === 0x42 && bytes[11] === 0x50) {
        return 'webp'; // RIFF....WEBP
      }
      if (bytes[0] === 0x42 && bytes[1] === 0x4D) {
        return 'bmp';
      }
    }
    const lower: string = imageUrl.toLowerCase();
    const fallbackExts: string[] = ['gif', 'png', 'jpg', 'jpeg', 'webp', 'bmp'];
    for (const ext of fallbackExts) {
      if (lower.includes(`.${ext}`)) {
        return ext === 'jpeg' ? 'jpg' : ext;
      }
    }
    return 'jpg';
  }

  /** 静态上下文 Toast（经主窗口 UIContext 弹出）。 */
  private static toast(message: string): void {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null) {
      return;
    }
    window.getLastWindow(context).then((win: window.Window): void => {
      win.getUIContext().getPromptAction().showToast({ message: message, duration: 2500 });
    }).catch((_error: BusinessError): void => {
      // 窗口获取失败仅日志，不打断保存
      hilog.warn(DOMAIN, 'FqImageSaver', '%{public}s', 'toast window unavailable');
    });
  }
}
