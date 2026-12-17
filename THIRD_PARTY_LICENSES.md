# 第三方开源许可声明

本文件汇总随本应用分发的第三方开源组件及其许可声明。应用内「关于 → 开源与条款」中也有对应说明。

---

## fq_legado（Legado 书源规则引擎）

- 用途：解析 Legado `BookSource` 规则（搜索 / 发现 / 详情 / 目录 / 正文），由本地 Rust 核心进程内执行。
- 来源：移植自开源项目 **hadc188/reader**（MIT License），书源格式遵循 [开源阅读 Legado](https://github.com/gedoor/legado)。
- 授权：MIT License。
- 说明：引擎源码位于本仓库的私有子模块 `crates/fq_legado`；依 MIT 要求，其版权与许可声明随本文件与应用内声明一并分发。

```
MIT License

Copyright (c) 2026 adc

Based on hadc188/reader (MIT License). See the upstream project for the
original copyright notice.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## 其他第三方组件

- **mpv-arkts / libmpv / FFmpeg**：视频与听书播放内核，遵循各自上游许可（GPL 兼容）。
- **@keke/color-picker**：HSB 颜色选择器组件（MIT）。
- 完整列表见应用内「关于 → 三方库」。
