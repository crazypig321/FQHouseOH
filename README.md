<h1 align="center">🏠 FQHouseOH</h1>
<div align="center">
  <img src="entry/src/main/resources/base/media/foreground.png" width="25%">
</div>
<p align="center">
  <b>小说 / 短剧 / 漫剧 / 漫画 / 听书聚合客户端 fqapp 的 HarmonyOS（鸿蒙）移植版</b>
</p>

<p align="center">
  <a href="https://www.gnu.org/licenses/gpl-3.0.html"><img src="https://img.shields.io/badge/License-GPL--3.0-blue.svg" alt="License: GPL-3.0"></a>
  <a href="https://www.harmonyos.com/"><img src="https://img.shields.io/badge/Platform-HarmonyOS-green.svg" alt="Platform: HarmonyOS"></a>
  <a href="https://developer.huawei.com/consumer/cn/arkts/"><img src="https://img.shields.io/badge/Language-ArkTS-orange.svg" alt="Language: ArkTS"></a>
  <a href="./CHANGELOG.md"><img src="https://img.shields.io/badge/升级日志-Changelog-blue.svg" alt="Changelog"></a>
</p>

---

**FQHouseOH** 是 [fqapp](https://github.com/ch6vip/fqapp)（作者：ch6vip）的 **HarmonyOS（鸿蒙）移植版**，使用 ArkTS / ArkUI 原生开发，更加丝滑流畅，重写带段评的自定义阅读器，支持沉浸光感，不依赖 Flutter 运行时。

> 🙏 本项目移植于 ch6vip 的 fqapp，感谢原项目提供的优秀设计与 Rust 后端核心。
> 🔗 原项目仓库：<https://github.com/ch6vip/fqapp>
> 📦 项目资源站：<https://crazypig321.github.io/FQHouseOH-Resources/>

---

## 📥 安装与使用

### 🚀 快速开始

1. **下载安装**
    - 从 [Releases](https://github.com/crazypig321/FQHouseOH/releases) 下载最新版 `.hap` 包，使用[小白调试助手](https://github.com/likuai2010/auto-installer)安装到 HarmonyOS 设备
    - 或者使用命令行构建： `hvigorw assembleHap`，然后安装生成的 `.hap` 包
    - 安装后首次启动会自动部署 Rust 后端运行时资源，并在本地启动 HTTP 服务

2. **开始使用**
    - 首页聚合书籍 / 短剧推荐流，支持搜索、榜单、详情浏览
    - 书架支持收藏与批量管理，浏览 / 收听 / 观看记录自动保存
    - 设置页可切换深色模式、管理缓存、查看本地后端 Web UI

---

## ✨ 功能特性

| 功能              | 说明 |
|-----------------|--------------------------------------------------------------------|
| 📚 **聚合阅读**     | 小说 / 漫画阅读器，章节目录、书评章评、阅读进度记忆与统计 |
| 🎬 **短剧 / 漫剧**  | 视频流播放、剧集缓存离线观看、观看记录 |
| 🎧 **听书**       | 多音色 TTS 听书、倍速播放、后台播放、播控中心 / 实况窗显示 |
| 🎬 **mpv 播放内核** | 基于 mpv-arkts（libmpv）的视频与听书播放，支持倍速、后台播放 |
| 🔍 **搜索与榜单**    | 聚合搜索、榜单分类、作者主页 |
| ⭐ **书架收藏**      | 收藏管理、批量操作、浏览 / 收听 / 观看 / 阅读统计记录 |
| 🔄 **鸿蒙特性**     | 阅读 / 听书 / 漫画 / 视频 / 听视频直达链接分享（封面预览）、书架书单分享、碰一碰 / 隔空手势分享、本地书文件分享与打开导入；应用流转接续保留进度到其他鸿蒙设备续看续听 |
| ⬇️ **缓存管理**     | 章节 / 剧集（可导出）/ 听书 / 漫画离线缓存，分组手风琴管理；清除所有数据（记录 / 缓存 / 设置，自动重启） |
| 🌙 **深色模式**     | 跟随系统 / 浅色 / 深色三档切换，即时生效 |
| 🖥️ **本地后端**    | Rust 核心进程内运行 |
| ⚙️ **设置中心**     | 外观、播放、数据、服务、关于（更新日志 / 代理下载更新包 / 开源许可 / 支持作者）等 |

---

## 🌟 相比原版 fqapp 的特有功能

以下能力为本项目在原版 fqapp（什锦铺）基础上的新增或补齐，原版未提供：

| 特有功能               | 说明                                                                                                             |
|--------------------|----------------------------------------------------------------------------------------------------------------|
| 🔊 **TTS 在线朗读引擎**  | 可导入 httpTTS 在线引擎（legado 配置 JSON，粘贴 / 本地文件 / 网址均可），支持密钥、语气、速度档位声明；内置 Edge 朗读（后端直连微软语音合成，免自建服务，中英混读更自然），删除后可一键恢复 |
| 🗣️ **分角色朗读**      | 为旁白和每个角色绑定不同引擎与音色，对白与旁白自动切换；支持 AI 说话人识别（自配 OpenAI 兼容接口，未配置时按「角色名 + 说道」等规则离线识别），「他说道 / 她问道」按性别自动匹配音色            |
| 🎧 **听书体验增强**      | 来电等打断后焦点恢复自动续播；双击段落直接跳读；后文提前合成缓存，网络不稳或倍速时段落之间不再停顿；失败片段自动退避重试续读                                                 |
| 🐱 **7mao书源**      | 7mao书籍在线阅读（只读来源），与 fq源 / hg源 / sq并列                                                                            |
| 🎞️ **VVC 高清晰度可播** | 部分短剧最高清晰度为 VVC 编码，原版播放器无法播放（黑屏）；本项目自动走代下载解密链路，最高清晰度照常可看（fq源 / hg源均支持）                                          |
| 🎵 **真人听书解密加固**    | 真人讲书音频自动整章解密后播放，离线缓存不落坏文件；CDN 调度异常时自动换线路、换签名重试，不再播出电流音或直接失败                                                    |
| 🛡️ **取流自愈**       | 平台风控控空时自动换身份、换线路并走 SDK 兜底恢复，播放间歇性失败大多可自行恢复，无需手动重启或等窗口期                                                         |
| 📱 **鸿蒙生态原生**      | 应用流转接续（进度接续到其他鸿蒙设备续看续听）、碰一碰 / 隔空手势分享、播控中心 / 实况窗显示、sheet 与弹窗沉浸光感模糊、HDS 系统组件原生 UI                                |
| 📖 **Legado 书源**    | 支持导入开源阅读（Legado）书源，书源书可搜索、发现、阅读 / 听书 / 看漫画 / 看视频，支持换源、缓存、分享与备份，详见下方「Legado 书源」章节 |

---

## 📖 Legado 书源（技术实现与开源协议）

### 技术实现

- **规则引擎**：`crates/fq_legado`（Rust，私有子模块），移植自 MIT 参考实现 `hadc188/reader`，结构对齐上游以便同步；负责解析 Legado `BookSource` 规则（`ruleSearch` / `ruleExplore` / `ruleBookInfo` / `ruleToc` / `ruleContent`，含 JS 规则），由本地 Rust 核心进程内执行
- **后端接口**：本地后端提供 `/api/v1/legado/*`（search / explore / exploreKinds / bookInfo / toc / content），请求体随行携带书源 JSON；ArkTS 侧统一经 `FqBackend` 调用
- **ArkTS 集成**：书源库（来源、分组、启用状态）以 JSON 文件持久化，由 `FqLegadoSourcesStore` 管理并广播变更；统一详情页按书源 `bookSourceType` 分流，正文 / 图片 / 音频 / 视频分别经 `FqLegadoReaderContext` 等上下文注入对应页面
- **书源格式**：兼容开源阅读（gedoor/legado）的 `BookSource` JSON，不修改书源本身；书源由用户自行导入，应用不内置、不托管任何书源内容

### 开源协议

- **`fq_legado` 引擎**：MIT License，Copyright (c) 2026 adc，基于 `hadc188/reader`（MIT License）；完整许可声明见 [`THIRD_PARTY_LICENSES.md`](./THIRD_PARTY_LICENSES.md)（引擎源码位于私有子模块 `crates/fq_legado`），应用内「关于 → 开源与条款 → Legado 书源开源声明」同步展示
- **本项目主体**：GNU General Public License v3.0（GPL-3.0）
- **书源内容**：书源 JSON 的版权与使用条款归各书源作者及相关站点所有，使用须遵守来源站点条款与当地法律法规


---

## 🛠️ 技术栈

| 依赖 | 说明 |
| --- | --- |
| **ArkTS / ArkUI**（`@ComponentV2`） | 应用主体，状态驱动 V2 模型，UI 大框架对齐 musicfreeOH |
| **HDS 组件库**（`@kit.UIDesignKit`） | 标题栏 / 底部页签 / 半模态等系统级 UI 组件 |
| **Rust 核心**（vendored `fqapi_core`） | 进程内本地 HTTP 服务（`127.0.0.1:8080`）|
| **Node-API 绑定**（`crates/fqapi_napi`） | 手写 `libfqapi_napi.so` 适配层，ArkTS 经其驱动 Rust 核心 |
| **fq_legado**（Rust） | Legado 书源规则引擎（MIT，移植自 `hadc188/reader`）：搜索 / 发现 / 详情 / 目录 / 正文解析，本地后端 `/api/v1/legado/*` 提供 |
| **mpv-arkts**（`@mpv-ohos/mpv-arkts`） | HarmonyOS libmpv 绑定，视频 / 听书播放内核 |
| **@keke/color-picker** | HSB 颜色选择器组件，主题色 / 阅读主题自定义取色 |
| **Asset Store Kit**（`@kit.AssetStoreKit`） | 设备池密钥安全存储，不可用时降级明文池 |

---

## 🚀 环境与构建

1. 安装 [DevEco Studio](https://developer.huawei.com/consumer/cn/deveco-studio/)（含 HarmonyOS SDK，API 26+），并配置 `DEVECO_HOME` 环境变量
2. 安装 Rust 与 `aarch64-unknown-linux-ohos` target（Ohos NDK 工具链）
3. 使用 DevEco Studio 打开本项目根目录，等待 ohpm 依赖同步完成
4. 连接 HarmonyOS 设备或启动模拟器，配置签名后即可运行调试

**命令行构建：**

```powershell
# 1. 交叉编译 Rust 核心为 libfqapi_napi.so（产物自动拷贝到 entry/libs/arm64-v8a/）
pwsh scripts/build_rust_ohos.ps1

# 2. 构建 HAP
hvigorw assembleHap
```

---

## ⚠️ 免责声明

本软件仅供**交流与学习**使用，是一款开源、免费的本地播放 / 阅读工具，请勿相信付费渠道资源。

- 软件本身**不内置、不提供**任何书籍、短剧、漫剧、漫画、听书内容
- 所有内容均来自**第三方网络接口**聚合，其内容的合法性、准确性与版权状况由相应提供方负责，与本软件无关

请遵守您所在地区的法律法规，合理、适度地使用本软件。因下载或使用本软件而产生的任何直接或间接责任，均由使用者自行承担。

---

## 📄 开源许可

本项目基于 [GPL-3.0](https://www.gnu.org/licenses/gpl-3.0.html) 协议开源，同时遵循原项目 fqapp 的开源协议要求。

---

## 💖 致谢

- [fqapp](https://github.com/ch6vip/fqapp) 及其作者 **ch6vip** —— 本项目移植自该项目
- [Legado / 开源阅读](https://github.com/gedoor/legado) —— 书源格式与规则体系
- [hadc188/reader](https://github.com/hadc188/reader) —— Legado 书源规则引擎（MIT），本项目的 `fq_legado` 引擎移植自该实现
- [mpv-arkts](https://gitcode.com/openharmony-tpc/mpv-arkts) —— HarmonyOS libmpv 绑定
- [@keke/color-picker](https://gitee.com/oh_keke/keke/blob/main/packages/ColorPicker/README.md) —— HSB 颜色选择器组件
- [musicfreeOH](https://github.com/crazypig321/MusicFreeOH) —— UI 大框架与组件设计参考

---

## 👍 支持作者

- 如果你也喜欢 FQHouseOH 项目，欢迎打赏作者（微信 / 支付宝）
<div align="center">
  <img src="entry/src/main/resources/base/media/erweima.png" width="35%">
</div>
> ⭐ 如果这个项目对你有帮助，欢迎给本项目 FQHouseOH 和原项目 [fqapp](https://github.com/ch6vip/fqapp) 点个 Star 支持一下～
>
