/**
 * 数值气泡图标工具（rawfile bubble 系列，共 100 张；段评样式多套图标目录）：
 * - 1 ~ 99 → bubble-XX.svg（两位补零，图标即数值气泡）；
 * - > 99（≥100）→ bubble_99plus.svg（统一 99+）；
 * - ≤ 0 无对应图标，钳到 bubble-01.svg；
 * - 样式下标：0 圆角（bubble/，默认）/ 1 方形（bubble_square/）/ 2 胶囊（bubble_capsule/）
 *   / 3 五角星（bubble_star/）/ 4 心形（bubble_heart/）/ 5 六边形（bubble_hexagon/）。
 * 返回路径可直接用于 Image($rawfile(path))，或用 fqBubbleIcon() 一步取 Resource。
 */
import { drawing } from '@kit.ArkGraphics2D';

/** 气泡图标 rawfile 子目录（下标 = 段评样式）。 */
const FQ_BUBBLE_DIRS: string[] = [
  'bubble', 'bubble_square', 'bubble_capsule',
  'bubble_star', 'bubble_heart', 'bubble_hexagon',
];
/** 数值气泡上限（超过统一显示 99+ 图标）。 */
const FQ_BUBBLE_MAX: number = 99;

/** 段评样式数量（与 FQ_BUBBLE_DIRS 长度一致）。 */
export const FQ_PARAGRAPH_COMMENT_STYLE_COUNT: number = FQ_BUBBLE_DIRS.length;

/** 样式下标钳制到合法目录范围（非法回退 0 圆角）。 */
export function fqBubbleStyleClamp(style: number): number {
  if (!Number.isFinite(style)) {
    return 0;
  }
  return Math.min(FQ_BUBBLE_DIRS.length - 1, Math.max(0, Math.trunc(style)));
}

/** 数值 → 气泡图标 rawfile 路径（样式选目录；bubble-01.svg … bubble-99.svg / bubble_99plus.svg）。 */
export function fqBubbleIconPath(value: number, style: number = 0): string {
  const dir: string = FQ_BUBBLE_DIRS[fqBubbleStyleClamp(style)];
  const n: number = Math.trunc(value);
  if (n > FQ_BUBBLE_MAX) {
    return `${dir}/bubble_99plus.svg`;
  }
  const clamped: number = n < 1 ? 1 : n;
  const pad: string = clamped < 10 ? '0' : '';
  return `${dir}/bubble-${pad}${clamped}.svg`;
}

/** 数值 → 气泡图标资源（直接用于 Image(fqBubbleIcon(n, style))）。 */
export function fqBubbleIcon(value: number, style: number = 0): Resource {
  return $rawfile(fqBubbleIconPath(value, style));
}

/** 段评气泡着色滤镜：color 非空用自选色，空串跟随正文文字色（fallbackColor 缺省回退主题图标色）。 */
export function fqParagraphCommentColorFilter(color: string, fallbackColor?: ResourceColor): drawing.ColorFilter {
  const fallback: ResourceColor = fallbackColor !== undefined ? fallbackColor : $r('sys.color.icon_tertiary');
  const blendColor: ResourceColor = color.length > 0 ? color : fallback;
  return drawing.ColorFilter.createBlendModeColorFilter(
    drawing.Tool.makeColorFromResourceColor(blendColor), drawing.BlendMode.SRC_IN);
}
