import { HSBColorPicker, HSBColorPickerLayout } from '@keke/color-picker';
import { DialogManager } from '../../utils/DialogUtils';

const SpaceV: Length = 8

/** 单个数值输入（R/G/B/H/S/V）：@Param 响应式，外部改色时输入框内容会跟着刷新。 */
@ComponentV2
struct ColorInputField {
  @Param label: string = '';
  @Param value: string = '';
  @Event onChange: (next: string) => void = (next: string): void => {
  };

  build() {
    Row({ space: SpaceV }) {
      Text(this.label)
        .fontSize(10)
        .fontColor($r('sys.color.font_tertiary'))
        .fontWeight(FontWeight.Medium)
      TextInput({ text: this.value })
        .type(InputType.Number)
        .fontSize(13)
        .fontColor($r('sys.color.font_primary'))
        .textAlign(TextAlign.Center)
        .height(34)
        .layoutWeight(1)
        .padding({ left: 2, right: 2 })
        .borderRadius(8)
        .backgroundColor($r('sys.color.comp_background_secondary'))
        .onChange((next: string): void => {
          this.onChange(next);
        })
    }
    .layoutWeight(1)
  }
}

/**
 * 自定义颜色弹窗内容：HSB 取色器 + RGB 一排 / HSV 一排 / HEX 一排输入。
 * 输入框可直接改色并同步 DialogManager.customColorInitial / customColorPicked；
 * RGB/HSV 输入只刷新其他字段与取色器，不改写当前正在输入的那一排，避免光标跳动。
 */
@ComponentV2
export struct FQColorPicker {
  /** 取色器当前色（含透明度时形如 #RRGGBBAA；输入改色则退回 #RRGGBB）。 */
  @Local pickerColor: string = DialogManager.customColorInitial;
  @Local rText: string = '0';
  @Local gText: string = '0';
  @Local bText: string = '0';
  @Local hText: string = '0';
  @Local sText: string = '0';
  @Local vText: string = '0';
  @Local hexText: string = '#000000';
  /** 颜色名称输入框当前值（仅名称模式下展示）。 */
  @Local colorName: string = '';

  aboutToAppear(): void {
    this.colorName = DialogManager.customColorName;
    this.syncFromColor(DialogManager.customColorInitial);
  }

  /** 把任意颜色串（#RGB/#RRGGBB/#RRGGBBAA）同步到全部输入框与取色器。 */
  private syncFromColor(color: string): void {
    const rgb: number[] | null = this.parseHexRgb(color);
    if (rgb === null) {
      return;
    }
    const hsv: number[] = this.rgbToHsv(rgb[0], rgb[1], rgb[2]);
    this.pickerColor = color;
    this.rText = `${rgb[0]}`;
    this.gText = `${rgb[1]}`;
    this.bText = `${rgb[2]}`;
    this.hText = `${hsv[0]}`;
    this.sText = `${hsv[1]}`;
    this.vText = `${hsv[2]}`;
    this.hexText = color.toUpperCase();
  }

  /** 取色器拖选：更新回传色 + 输入框（不覆盖起始色，保持原有确认语义）。 */
  private onPickerChange(value: string): void {
    DialogManager.customColorPicked = value;
    this.syncFromColor(value);
  }

  /** RGB 任一输入变化：三值合法则实时改色（不重写 RGB 三个输入框）。 */
  private onRgbInput(): void {
    const r: number = this.clampInt(this.rText, 0, 255, -1);
    const g: number = this.clampInt(this.gText, 0, 255, -1);
    const b: number = this.clampInt(this.bText, 0, 255, -1);
    if (r < 0 || g < 0 || b < 0) {
      return;
    }
    this.applyRgb(r, g, b, false);
  }

  /** HSV 任一输入变化：H 0-360 / S,V 0-100，合法则转 RGB 实时改色（不重写 HSV）。 */
  private onHsvInput(): void {
    const h: number = this.clampInt(this.hText, 0, 360, -1);
    const s: number = this.clampInt(this.sText, 0, 100, -1);
    const v: number = this.clampInt(this.vText, 0, 100, -1);
    if (h < 0 || s < 0 || v < 0) {
      return;
    }
    const rgb: number[] = this.hsvToRgb(h, s, v);
    this.applyRgb(rgb[0], rgb[1], rgb[2], true);
  }

  /** HEX 输入变化：合法时同步 RGB/HSV/取色器；输入框保留用户原文。 */
  private onHexInput(value: string): void {
    this.hexText = value;
    const rgb: number[] | null = this.parseHexRgb(value);
    if (rgb === null) {
      return;
    }
    const digits: string = value.trim().replace('#', '');
    const base: string = this.toHex(rgb[0], rgb[1], rgb[2]);
    const full: string = digits.length === 8 ? `#${digits.toUpperCase()}` : base;
    const hsv: number[] = this.rgbToHsv(rgb[0], rgb[1], rgb[2]);
    this.pickerColor = full;
    this.rText = `${rgb[0]}`;
    this.gText = `${rgb[1]}`;
    this.bText = `${rgb[2]}`;
    this.hText = `${hsv[0]}`;
    this.sText = `${hsv[1]}`;
    this.vText = `${hsv[2]}`;
    this.commitColor(full);
  }

  /** RGB 改色落点：写回取色器/HEX/HSV（可选重写 RGB 字段）并同步弹窗变量。 */
  private applyRgb(r: number, g: number, b: number, updateRgbFields: boolean): void {
    const base: string = this.toHex(r, g, b);
    const alpha: string = this.alphaPrefix();
    const full: string = alpha.length === 2 ? `#${alpha}${base.substring(1)}` : base;
    const hsv: number[] = this.rgbToHsv(r, g, b);
    this.pickerColor = full;
    this.hexText = full.toUpperCase();
    this.hText = `${hsv[0]}`;
    this.sText = `${hsv[1]}`;
    this.vText = `${hsv[2]}`;
    if (updateRgbFields) {
      this.rText = `${r}`;
      this.gText = `${g}`;
      this.bText = `${b}`;
    }
    this.commitColor(full);
  }

  /** 输入确定颜色：同步起始色与回传色（确认后回传的就是这个值）。 */
  private commitColor(color: string): void {
    DialogManager.customColorInitial = color;
    DialogManager.customColorPicked = color;
  }

  /** 当前透明度前缀（HSBColorPicker 的 8 位格式为 #AARRGGBB）；无透明度返回空串。 */
  private alphaPrefix(): string {
    const color: string = this.pickerColor.trim();
    if (color.length === 9 && color.startsWith('#')) {
      return color.substring(1, 3).toUpperCase();
    }
    return '';
  }

  /** 解析 #RGB/#RRGGBB/#AARRGGBB 为 [r,g,b]；非法返回 null。 */
  private parseHexRgb(value: string): number[] | null {
    let text: string = value.trim();
    if (text.startsWith('#')) {
      text = text.substring(1);
    }
    if (text.length === 3) {
      const r0: string = text.substring(0, 1);
      const g0: string = text.substring(1, 2);
      const b0: string = text.substring(2, 3);
      text = `${r0}${r0}${g0}${g0}${b0}${b0}`;
    }
    if (text.length !== 6 && text.length !== 8) {
      return null;
    }
    // 8 位是 #AARRGGBB（Alpha 在前），RGB 取后六位
    const rgbText: string = text.length === 8 ? text.substring(2, 8) : text;
    if (!/^[0-9a-fA-F]{6}$/.test(rgbText)) {
      return null;
    }
    return [
      Number.parseInt(rgbText.substring(0, 2), 16),
      Number.parseInt(rgbText.substring(2, 4), 16),
      Number.parseInt(rgbText.substring(4, 6), 16),
    ];
  }

  /** 数值输入钳制：非法返回 fallback；合法超界按边界收口。 */
  private clampInt(text: string, min: number, max: number, fallback: number): number {
    const trimmed: string = text.trim();
    if (trimmed.length === 0) {
      return fallback;
    }
    const value: number = Number.parseInt(trimmed, 10);
    if (Number.isNaN(value)) {
      return fallback;
    }
    return Math.min(max, Math.max(min, value));
  }

  /** RGB → [H(0-360), S(0-100), V(0-100)]。 */
  private rgbToHsv(r: number, g: number, b: number): number[] {
    const rn: number = r / 255;
    const gn: number = g / 255;
    const bn: number = b / 255;
    const max: number = Math.max(rn, Math.max(gn, bn));
    const min: number = Math.min(rn, Math.min(gn, bn));
    const delta: number = max - min;
    let h: number = 0;
    if (delta > 0) {
      if (max === rn) {
        h = 60 * (((gn - bn) / delta) % 6);
      } else if (max === gn) {
        h = 60 * ((bn - rn) / delta + 2);
      } else {
        h = 60 * ((rn - gn) / delta + 4);
      }
    }
    if (h < 0) {
      h += 360;
    }
    const s: number = max === 0 ? 0 : delta / max;
    return [Math.round(h), Math.round(s * 100), Math.round(max * 100)];
  }

  /** HSV(H 0-360, S/V 0-100) → [r,g,b]。 */
  private hsvToRgb(h: number, s: number, v: number): number[] {
    const hue: number = ((h % 360) + 360) % 360;
    const sn: number = s / 100;
    const vn: number = v / 100;
    const c: number = vn * sn;
    const x: number = c * (1 - Math.abs((hue / 60) % 2 - 1));
    const m: number = vn - c;
    let rn: number = 0;
    let gn: number = 0;
    let bn: number = 0;
    if (hue < 60) {
      rn = c;
      gn = x;
    } else if (hue < 120) {
      rn = x;
      gn = c;
    } else if (hue < 180) {
      gn = c;
      bn = x;
    } else if (hue < 240) {
      gn = x;
      bn = c;
    } else if (hue < 300) {
      rn = x;
      bn = c;
    } else {
      rn = c;
      bn = x;
    }
    return [
      Math.round((rn + m) * 255),
      Math.round((gn + m) * 255),
      Math.round((bn + m) * 255),
    ];
  }

  /** [r,g,b] → #RRGGBB（大写）。 */
  private toHex(r: number, g: number, b: number): string {
    return `#${this.hexPart(r)}${this.hexPart(g)}${this.hexPart(b)}`;
  }

  private hexPart(value: number): string {
    return value.toString(16).padStart(2, '0').toUpperCase();
  }

  build() {
    List({ space: 12 }) {
      if (DialogManager.customColorWithName) {
        ListItem() {
          Row({ space: SpaceV }) {
            Text('名称')
              .fontSize(10)
              .fontColor($r('sys.color.font_tertiary'))
              .fontWeight(FontWeight.Medium)
            TextInput({ text: this.colorName, placeholder: '颜色名称（可选）' })
              .maxLength(8)
              .fontSize(13)
              .fontColor($r('sys.color.font_primary'))
              .height(34)
              .padding({ left: 10, right: 10 })
              .borderRadius(8)
              .backgroundColor($r('sys.color.comp_background_secondary'))
              .layoutWeight(1)
              .onChange((value: string): void => {
                const trimmed: string = value.substring(0, 8);
                this.colorName = trimmed;
                DialogManager.customColorName = trimmed;
              })
          }
          .width('100%')
        }
      }

      ListItem(){
        HSBColorPicker({
          color: this.pickerColor,
          layout: HSBColorPickerLayout.COLUMN,
          radius: 8,
          showAlpha: true,
          onChange: (value: string): void => {
            this.onPickerChange(value);
          },
        })
          .width('100%')
          .height(320)
      }

      ListItem() {
        Row({ space: SpaceV }) {
          ColorInputField({
            label: 'R',
            value: this.rText,
            onChange: (next: string): void => {
              this.rText = next;
              this.onRgbInput();
            },
          })
          ColorInputField({
            label: 'G',
            value: this.gText,
            onChange: (next: string): void => {
              this.gText = next;
              this.onRgbInput();
            },
          })
          ColorInputField({
            label: 'B',
            value: this.bText,
            onChange: (next: string): void => {
              this.bText = next;
              this.onRgbInput();
            },
          })
        }
        .width('100%')
      }

      ListItem() {
        Row({ space: SpaceV }) {
          ColorInputField({
            label: 'H',
            value: this.hText,
            onChange: (next: string): void => {
              this.hText = next;
              this.onHsvInput();
            },
          })
          ColorInputField({
            label: 'S',
            value: this.sText,
            onChange: (next: string): void => {
              this.sText = next;
              this.onHsvInput();
            },
          })
          ColorInputField({
            label: 'V',
            value: this.vText,
            onChange: (next: string): void => {
              this.vText = next;
              this.onHsvInput();
            },
          })
        }
        .width('100%')
      }

      ListItem() {
        Row({ space: SpaceV }) {
          Text('HEX')
            .fontSize(10)
            .fontColor($r('sys.color.font_tertiary'))
            .fontWeight(FontWeight.Medium)
          TextInput({ text: this.hexText })
            .fontSize(13)
            .fontColor($r('sys.color.font_primary'))
            .height(34)
            .padding({ left: 10, right: 10 })
            .borderRadius(8)
            .backgroundColor($r('sys.color.comp_background_secondary'))
            .layoutWeight(1)
            .onChange((value: string): void => {
              this.onHexInput(value);
            })
        }
        .width('100%')
      }
    }.width('100%')
    .scrollBar(BarState.Off)
  }
}
