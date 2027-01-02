/**
 * 漫画分页画布（ComicPage 仿真/覆盖模式专用，架构对齐小说页固定绑定——不做层轮换）：
 * - PixelMap 源：NodeContainer + 常驻 RenderNode 同帧 Contain 绘制。提交翻页换源只换
 *   host.pixelMap 引用并 invalidate 标脏（draw 实时读 host 状态），不清树重建——
 *   clearChildren + appendChild 重建当帧新节点未绘，会黑屏透出一帧（提交瞬间闪黑根因）；
 * - 字符串源（预解码未就绪/失败的 URL 回退）：退回 Image 异步加载（降级路径）；
 * - 空串：空白（无图槽位，由调用方 if 守卫保证不进来）。
 */

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { display, DrawContext, FrameNode, NodeController, RenderNode, UIContext } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';

/** 画布渲染节点：按宿主控制器状态 Contain 适配绘制位图。 */
class FqComicCanvasRenderNode extends RenderNode {
  private readonly host: FqComicCanvasController;

  constructor(host: FqComicCanvasController) {
    super();
    this.host = host;
  }

  draw(context: DrawContext): void {
    const pm: image.PixelMap | null = this.host.pixelMap;
    const cw: number = this.host.widthPx;
    const ch: number = this.host.heightPx;
    if (pm === null || cw <= 0 || ch <= 0) {
      return;
    }
    const info: image.ImageInfo = pm.getImageInfoSync();
    const iw: number = info.size.width;
    const ih: number = info.size.height;
    if (iw <= 0 || ih <= 0) {
      return;
    }
    // Contain：等比缩放居中，短边贴合
    const scale: number = Math.min(cw / iw, ch / ih);
    const dw: number = iw * scale;
    const dh: number = ih * scale;
    const dx: number = (cw - dw) / 2;
    const dy: number = (ch - dh) / 2;
    const dst: common2D.Rect = { left: dx, top: dy, right: dx + dw, bottom: dy + dh };
    context.canvas.drawImageRect(pm, dst,
      new drawing.SamplingOptions(drawing.FilterMode.FILTER_MODE_LINEAR));
    this.drawSrOverlay(context, cw, ch);
  }

  /**
   * 超分扫描替换覆盖层：overlay 是 4 倍超分位图，纵横比与主图一致，
   * 直接复用同一 Contain 公式算它自己的适配矩形（即使两者解码尺寸略有差异也能严丝合缝对齐）；
   * clip 矩形宽度 = progress × 矩形宽（左→右扫描），再在 clip 右缘画 1vp 纵向引导线，
   * 对齐自动翻页扫描线的视觉语言。
   */
  private drawSrOverlay(context: DrawContext, cw: number, ch: number): void {
    const overlay: image.PixelMap | null = this.host.srOverlayPixelMap;
    const progress: number = this.host.srProgress;
    if (overlay === null || progress <= 0) {
      return;
    }
    const info: image.ImageInfo = overlay.getImageInfoSync();
    const ow: number = info.size.width;
    const oh: number = info.size.height;
    if (ow <= 0 || oh <= 0) {
      return;
    }
    const scale: number = Math.min(cw / ow, ch / oh);
    const dw: number = ow * scale;
    const dh: number = oh * scale;
    const dx: number = (cw - dw) / 2;
    const dy: number = (ch - dh) / 2;
    const clamped: number = Math.min(1, Math.max(0, progress));
    const clipRight: number = dx + dw * clamped;
    const clipRect: common2D.Rect = { left: dx, top: dy, right: clipRight, bottom: dy + dh };
    context.canvas.save();
    context.canvas.clipRect(clipRect);
    const dst: common2D.Rect = { left: dx, top: dy, right: dx + dw, bottom: dy + dh };
    context.canvas.drawImageRect(overlay, dst,
      new drawing.SamplingOptions(drawing.FilterMode.FILTER_MODE_LINEAR));
    context.canvas.restore();
    // 引导线：1vp 宽纯白 20% 透明（rgba(255,255,255,0.20)）
    const pen: drawing.Pen = new drawing.Pen();
    pen.setStrokeWidth(this.host.densityPx());
    const lineColor: common2D.Color = { alpha: 51, red: 255, green: 255, blue: 255 };
    pen.setColor(lineColor);
    context.canvas.attachPen(pen);
    context.canvas.drawLine(clipRight, dy, clipRight, dy + dh);
    context.canvas.detachPen();
  }
}

/** 画布宿主控制器：持绘制区尺寸与当前位图，invalidate 标脏常驻节点驱动重绘。 */
export class FqComicCanvasController extends NodeController {
  private rootNode: FrameNode | null = null;
  private ui: UIContext | null = null;
  /** 常驻绘制节点（换源不重建，invalidate 标脏同帧出新图）。 */
  private drawNode: FqComicCanvasRenderNode | null = null;
  /** 绘制区尺寸（px）。 */
  public widthPx: number = 0;
  public heightPx: number = 0;
  /** 待绘位图（null = 空白）。 */
  public pixelMap: image.PixelMap | null = null;
  /** 超分扫描覆盖位图（null = 无扫描替换动效）。 */
  public srOverlayPixelMap: image.PixelMap | null = null;
  /** 扫描进度（0-1，左→右）。 */
  public srProgress: number = 0;

  /** 密度（px/vp），引导线 1vp 宽换算成 px。 */
  public densityPx(): number {
    const ui: UIContext | null = this.ui;
    if (ui !== null) {
      const px: number = ui.vp2px(1);
      if (px > 0) {
        return px;
      }
    }
    return 1;
  }

  makeNode(uiContext: UIContext): FrameNode {
    this.ui = uiContext;
    this.drawNode = null;
    this.rootNode = new FrameNode(uiContext);
    this.applyRootFrame();
    this.mountDrawNode();
    return this.rootNode;
  }

  /** 尺寸/位图变化后重绘：同步 frame 后标脏常驻节点（不清树——清树重建当帧不绘，黑屏一帧）。 */
  public invalidate(): void {
    this.applyRootFrame();
    this.mountDrawNode();
    const node: FqComicCanvasRenderNode | null = this.drawNode;
    const ui: UIContext | null = this.ui;
    if (node !== null && ui !== null) {
      node.frame = {
        x: 0,
        y: 0,
        width: ui.px2vp(this.widthPx),
        height: ui.px2vp(this.heightPx),
      };
      node.invalidate();
    }
  }

  private applyRootFrame(): void {
    const root: FrameNode | null = this.rootNode;
    const ui: UIContext | null = this.ui;
    if (root === null || ui === null) {
      return;
    }
    const renderNode = root.getRenderNode();
    if (renderNode !== null) {
      renderNode.frame = {
        x: 0,
        y: 0,
        width: ui.px2vp(this.widthPx),
        height: ui.px2vp(this.heightPx),
      };
    }
  }

  /** 首挂载创建常驻绘制节点（幂等：已存在则跳过）。 */
  private mountDrawNode(): void {
    const root: FrameNode | null = this.rootNode;
    const ui: UIContext | null = this.ui;
    if (root === null || ui === null || this.drawNode !== null) {
      return;
    }
    const renderNode = root.getRenderNode();
    if (renderNode !== null) {
      const node: FqComicCanvasRenderNode = new FqComicCanvasRenderNode(this);
      // 渲染节点须显式设 frame（vp）：0 尺寸节点被裁剪不绘制（黑屏根因）
      node.frame = {
        x: 0,
        y: 0,
        width: ui.px2vp(this.widthPx),
        height: ui.px2vp(this.heightPx),
      };
      renderNode.appendChild(node);
      this.drawNode = node;
    }
  }
}

@ComponentV2
export struct FqComicCanvas {
  /** 图源：PixelMap（同帧绘制）/ URL 字符串（Image 异步回退）。 */
  @Param source: image.PixelMap | string = '';
  /** 绘制区高（vp，与分页图片定高一致）。 */
  @Param heightVp: number = 0;
  /** 超分扫描覆盖位图（仅当前槽位传入；null = 不做扫描替换绘制）。 */
  @Param srOverlayPixelMap: image.PixelMap | null = null;
  /** 超分扫描进度（0-1）。 */
  @Param srProgress: number = 0;

  private controller: FqComicCanvasController = new FqComicCanvasController();
  /** 上次同步进控制器的源（引用比较去重，免重复 invalidate）。 */
  private lastSource: image.PixelMap | string = '';

  aboutToAppear(): void {
    this.syncSource();
    this.syncOverlay();
  }

  @Monitor('source')
  onSourceChange(): void {
    this.syncSource();
  }

  @Monitor('srOverlayPixelMap', 'srProgress')
  onOverlayChange(): void {
    this.syncOverlay();
  }

  /** 覆盖层同步：位图/进度变化标脏常驻节点驱动 Canvas 重绘。 */
  private syncOverlay(): void {
    if (this.controller.srOverlayPixelMap === this.srOverlayPixelMap
      && this.controller.srProgress === this.srProgress) {
      return;
    }
    this.controller.srOverlayPixelMap = this.srOverlayPixelMap;
    this.controller.srProgress = this.srProgress;
    this.controller.invalidate();
  }

  /** 源同步：PixelMap 入控制器换绘；字符串清空位图（Image 分支接管显示）。 */
  private syncSource(): void {
    const src: image.PixelMap | string = this.source;
    if (src === this.lastSource) {
      return;
    }
    this.lastSource = src;
    this.controller.pixelMap = typeof src !== 'string' ? src : null;
    this.controller.invalidate();
  }

  build() {
    if (typeof this.source === 'string') {
      Image(this.source)
        .width('100%')
        .height(this.heightVp)
        .objectFit(ImageFit.Contain)
        .draggable(false)
    } else {
      NodeContainer(this.controller)
        .width('100%')
        .height(this.heightVp)
        .onAreaChange((_oldArea: Area, newArea: Area): void => {
          this.onCanvasAreaChange(newArea);
        })
    }
  }

  /** 首布局/定高变化：px 尺寸入控制器并重绘。 */
  private onCanvasAreaChange(area: Area): void {
    const wVp: number = typeof area.width === 'number' ? area.width : 0;
    const hVp: number = typeof area.height === 'number' ? area.height : 0;
    const density: number = this.densityPx();
    const widthPx: number = Math.round(wVp * density);
    const heightPx: number = Math.round(hVp * density);
    if (widthPx !== this.controller.widthPx || heightPx !== this.controller.heightPx) {
      this.controller.widthPx = widthPx;
      this.controller.heightPx = heightPx;
      this.controller.invalidate();
    }
  }

  /** 密度（px/vp）。 */
  private densityPx(): number {
    const displayData: display.Display = display.getDefaultDisplaySync();
    return displayData.densityPixels > 0 ? displayData.densityPixels : 1;
  }
}
