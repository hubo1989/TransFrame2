# TransFrame 2

**在 macOS 上一键截图、标注、识别与翻译。**

TransFrame 2 是一款菜单栏应用：按下快捷键的瞬间冻结屏幕，直接在冻结画面上框选、标注、打码，并就地识别或翻译其中的文字。
它是 TransFrame 1.x 的全新重写版，以独立应用（`com.transframe.v2`）安装，可与 1.x 同时运行，不导入 1.x 的设置、密钥和历史。

[English](README.md) · **[文档站](https://hubo1989.github.io/TransFrame2/zh-CN/)** · [更新日志](CHANGELOG.md) · [参与贡献](CONTRIBUTING.md) · [安全](SECURITY.md)

> **[下载最新版](https://github.com/hubo1989/TransFrame2/releases/latest)。** 遇到问题请在 GitHub 提交 Issue。
>
> 📖 **文档站 —— <https://hubo1989.github.io/TransFrame2/zh-CN/>**：安装与权限、截图与标注、OCR 与 Markdown 导出、翻译与文本润色、
> 完整快捷键参考、隐私、常见问题与更新日志，提供简体中文与 English 两种语言。

## 系统要求

- macOS 15 Sequoia 及以上，Apple 芯片与 Intel 通用。
- macOS 26 额外提供 Apple 翻译、结构化文档识别和 Apple 基础模型；其余功能在 15 上都可用。
- 权限：**屏幕录制**（截图）和**辅助功能**（文字翻译、文本润色与全局快捷键），首次启动的引导会逐步带你开启。

## 安装

1. 从 [Releases](https://github.com/hubo1989/TransFrame2/releases) 下载 `TransFrame-2-<版本号>.dmg`。
2. 打开后把 **TransFrame 2** 拖进「应用程序」。
3. 从「应用程序」启动，菜单栏出现图标，引导窗口会请求上面两项权限。

安装包使用 Developer ID 签名并经过 Apple 公证。磁盘镜像约 11 MB：ONNX Runtime 与 PaddleOCR 模型在首次使用本地 Paddle 引擎时
**按需下载**，应用本体内不打包任何大文件。

### 首次启动：权限

首次引导分三步 —— 欢迎、权限、完成。可以先跳过权限，之后在 **系统设置 › 隐私与安全性** 中开启。

| 权限 | 用途 |
|---|---|
| **屏幕录制** | 冻结并截取屏幕；没有它任何截图模式都无法工作。 |
| **辅助功能** | 读取其他应用中选中的文字（`⇧⌘Y`、`⇧⌘I`、`⇧⌘P`）、把结果写回原处，以及注册全局快捷键。 |

如果之后才补授权限，请退出并重新打开应用，让 macOS 应用新的授权。

### 在哪里找到它

TransFrame 2 **始终**出现在 **Command+Tab（`⌘⇥`）** 和 **Dock** 中，同时保留**菜单栏图标**，三者都是入口：
菜单栏列出全部截图模式、文字翻译与润色、屏幕取色、历史与设置；在没有可见窗口时从 Dock 或 `⌘⇥` 激活应用会打开 **设置**。

### 更新

更新通过 Sparkle 推送 —— **菜单栏 › 关于 TransFrame 2 › 检查更新…**，应用读取随每次发布一起签名发布的 appcast。
从 0.0.006 起，更新源允许跨源 HTTPS 重定向（appcast 通过 GitHub Release 的跳转提供），并在跨源时剥离敏感请求头，
因此当前已是最新版本时不会再误报「暂时无法检查更新」。

## 核心能力展示

**极速 1:1 识别与翻译对照** — 框选停稳即本机静默预跑 Apple Vision（1080p 点击出结果 P50 ~1.4 ms），搭配 1:1 等高贴边结果抽屉、原地覆盖译文与自动复制剪贴板：

![极速 1:1 识别与翻译对照](Docs/assets/showcase-ocr-translate.png)

**一帧冻结：标注、智能隐私打码与美化** — 13 种原生标注工具（含聚光灯与 2× 放大镜）、本机自动隐私打码、对象擦除与原图改字、渐变/社媒画布预设，以及支持直接拖出 PNG 的 Quick Access 悬浮预览条：

![一帧冻结标注、智能马赛克、放大镜与美化](Docs/assets/showcase-annotate-beautify.png)

**内置原生 ONNX（零 Python）+ 后台高精度 Markdown 导出** — 进程内集成 `PP-OCRv5_mobile` / `PP-OCRv5_server` ONNX Runtime，按需下载并校验 SHA-256；按 `M` 后台还原多栏排版、表格与代码块，不打断当前工作：

![内置原生 ONNX 与后台高精度 Markdown 导出](Docs/assets/showcase-markdown-onnx.png)

## 功能

### 截图
- **区域截图**（`⇧⌘4`）、**指针所在显示器全屏**（`⇧⌘3`）、**截图后翻译**（`⇧⌘T`）、**延时截图**（3 / 5 / 10 秒，可取消）和**滚动长截图**。按下快捷键时所有显示器同时冻结，视频和菜单都会停住；可选在截图时隐藏 Finder 桌面图标。
- **自动识别窗口**：高亮指针下的最上层窗口，单击选中，双击复制图片到剪贴板。按 Tab 切换重叠窗口，按空格切换自由框选。选区外单击或按 Esc 退出截图。
  可在「设置 › 通用 › 截图」中关闭。
- **精准辅助与快捷预览**：支持 `1:1`、`4:3`、`16:9`、`9:16` 固定比例框选、屏幕像素标尺，以及截图后的 **Quick Access 悬浮预览条**（支持直接拖出 PNG 到其他应用）。
- 方向键微移选区（Shift 一次 10 点，Option 调整大小），`C` 复制指针处像素的 HEX 色值，`回车` 或 ⌘C 复制并关闭，
  ⌘S 保存，`P` 钉图，`T` 翻译，`M` 导出 Markdown，`Esc` 逐级退出。

### 标注
- 13 种工具：矩形、椭圆、直线、箭头、手绘、高亮、马赛克、文字、编号、隐私遮挡、气泡、**聚光灯**和 **2 倍局部放大**（放大镜保留隐私遮挡），既可在冻结画面上直接画，也可在编辑器里画。
  字母键选工具，数字 1–9 按工具栏顺序选，按住 ⌘ 画正方形、正圆和 45° 线。
- **图上精修**：内置本地**对象擦除**（边缘像素修补，适合纯色与平缓渐变背景）与基于本机 Apple Vision 的**原图文字点击修改**，均支持撤销与导出。
- **每个按钮都有悬停提示**：名称、快捷键和一句用法，在全屏截图画面和结果抽屉上同样可见。
- **样式条**跟随当前工具或选中的标注：色板、屏幕取色、系统颜色、线宽、字号、马赛克强度、填充与填充色。刚画好的标注保持选中，
  可以立刻调整；改样式只改被调整的那一项，拖动一次滑块只记一步撤销。
- 移动、缩放、调整端点和气泡指向，方向键微移，⌫ 删除，50 步撤销。
- **美化与拼图**：圆角加柔和阴影，支持渐变背景、点阵壁纸与社媒画布预设（`1080×1080`、`1080×1350`、`1080×1920`），并支持横向、纵向和网格多图拼接。
- **智能马赛克**：在本机扫描图片，逐个高亮检出的隐私区域并一步打码（可撤销），然后提示「已完成打码，共 N 处」或「未检测到隐私信息」。

### 识别、翻译与 Markdown 导出
- **极速本地 OCR**：默认使用 **Apple Vision**，框选停稳后自动本机静默预跑，点击识别几乎零等待；macOS 26 额外提供 **Apple 文档识别**；内置原生进程内 **ONNX Runtime PaddleOCR（`PP-OCRv5_mobile`）**，按需下载并校验 SHA-256（无需安装 Python），同时支持 PaddleOCR 云端接口与视觉大模型（OpenAI 兼容、Claude、Gemini、本地模型）。
- **运行时按需下载**：ONNX Runtime 1.31.0 与模型在首次使用时下载到 `~/Library/Application Support/TransFrame2/`，并通过 `dlopen` 加载，
  因此应用本体只有约 11 MB。**设置 › 引擎 › PaddleOCR** 显示模型状态、**快速 / 精确** 模式，以及 **本地模型目录（精确模式）**：
  用 **浏览…** 指向自己的目录，用 **恢复默认目录** 回到默认位置，更改后会自动刷新模型状态。
- **原位 OCR 与翻译**：结果抽屉与选区等高并排展示，识别/翻译期间在选区上播放扫描光效，底部显示识别耗时，支持完成后**自动复制到剪贴板**（可在「设置 › 通用 › 自动复制」中分别开关）。识别出的行也可以直接在图上选择：悬停高亮，单击或拖拽选中，⌘C 复制，右键可「复制此行」「复制全部」或「翻译」。译文可直接画在图上 —— 原文下方、替换原文或自动（**设置 › 通用 › 图上译文**）。
- **后台高精度 Markdown 导出**：在截图工具栏或结果抽屉按 `M`，即可在后台异步转出结构化 Markdown（不阻塞当前操作），支持本地 `PP-OCRv5_server` ONNX（纯 Swift 几何还原多栏阅读顺序、标题、列表、代码块与表格）或云端 VLM（经本地隐私遮蔽），完成后在角落横幅一键复制或保存 `.md`。
- **翻译引擎**：Apple 翻译、MTranServer、OpenAI 兼容（可配置多个实例）、Claude、Gemini、Google、DeepL、百度；
  最多 5 个引擎组成兜底链，或 2–4 个引擎并排对比、切换不重译。
- 已经是目标语言的行保持原样：不发给任何引擎，图上也不会重复画一遍"译文"。

### 任意应用中的文字
- `⇧⌘Y` 翻译任意应用中选中的文字；`⇧⌘I` 翻译后写回原处，写入前先核对目标，失败时改用粘贴并恢复剪贴板。
- `⇧⌘P` —— **润色并替换选中文本**：用 **设置 › AI** 指定的引擎就地改写选中的文字，不做翻译。该动作与当前快捷键会显示在菜单栏；
  没有可用的 AI 引擎时菜单项保持禁用并说明原因。
- 三项均可在 **设置 › 快捷键** 中修改。

### 编辑器、钉图与历史
- 非破坏性裁剪，导出 PNG / JPEG / HEIC，上传到 PicGo、阿里云 OSS、腾讯云 COS 或七牛 Kodo。
- 钉图悬浮在其他窗口之上，滚轮缩放（25–400 %），⌥+滚轮调透明度，支持鼠标穿透和置顶。
- 翻译历史支持搜索、收藏、导出 JSON / CSV / Markdown 和可选的本机语义搜索；另有独立的取色历史（⌃⌘C 在任意位置取色），支持 HEX、RGB、SwiftUI 和 CSS OKLCH 格式复制。

### AI（全部可选）
- 保留结构的识别（表格、公式、代码）、智能操作（表格复制为 Markdown/CSV、打开链接、添加日程）、
  术语表「纠正并记住」、语气改写、按内容自动命名文件；在支持的系统上使用本机基础模型。

### 隐私
- 任何内容发往云端引擎之前，都会先在本机检测并遮蔽敏感信息（API 密钥、私钥、银行卡号、证件号、密码、邮箱地址、手机号）。你自己打的码始终会被烧录进图片。
  没有遥测，不需要账号；API 密钥保存在 macOS 钥匙串中。

### 界面
- 十种界面语言（简体中文、English、Deutsch、Español、Français、Italiano、日本語、한국어、Português、Русский），可在「设置 › 通用 › 界面」中切换。
- 所有控件都有悬停提示，支持 VoiceOver 标签，macOS 26 上使用 Liquid Glass，并为深色模式提供浅色应用图标。

## 快捷键

| 动作 | 默认 |
|---|---|
| 区域截图 | `⇧⌘4` |
| 全屏截图（指针所在显示器） | `⇧⌘3` |
| 截图后翻译 | `⇧⌘T` |
| 划词翻译 | `⇧⌘Y` |
| 翻译并插入 | `⇧⌘I` |
| 润色并替换选中文本 | `⇧⌘P` |
| 屏幕取色 | `⌃⌘C` |
| 打开图片 | `⌘O` |
| 翻译历史 | `⇧⌘H` |
| 设置 | `⌘,` |

全部全局快捷键都可以在「设置 › 快捷键」中修改；已被其他动作占用的组合会被拒绝。

| 截图时 | |
|---|---|
| 复制并关闭 | `回车`、`⌘C` |
| 保存 | `⌘S` |
| 钉图 | `P` |
| 翻译（工具栏上的 **T** 按钮） | `T` |
| 导出 Markdown | `M` |
| 复制指针处像素的 HEX 色值 | `C` |
| 切换窗口 / 自由框选 | `Tab` / 空格 |
| 撤销 / 重做 | `⌘Z` / `⇧⌘Z` |
| 逐级退出（文字 → 结果 → 工具 → 关闭） | `Esc` |

| 编辑时 | |
|---|---|
| 选择工具 | `R O L A D H M T N X B G U E`、`1`–`9` |
| 裁剪 / 钉图 | `C` / `P` |
| 应用裁剪或复制并关闭 | `回车` |
| 撤销 / 重做 | `⌘Z` / `⇧⌘Z` |
| 逐级退出 | `Esc` |

在截图画面中 `T`、`P`、`C`、`M` 被动作占用，文字与马赛克工具用 `8` 和 `7` 选中。
完整参考（含图上原位文字、钉图与标注工具表）见 [文档站](https://hubo1989.github.io/TransFrame2/zh-CN/guide/shortcuts)。

## 文档

双语文档站位于 [`docs-site/`](docs-site)（VitePress），由 [`.github/workflows/docs.yml`](.github/workflows/docs.yml) 在 `main` 上
`docs-site/**` 或 `Docs/assets/**` 变更时自动构建并发布到 GitHub Pages。

```sh
cd docs-site
npm ci
npm run docs:build     # 同步 Docs/assets 与 CHANGELOG.md、检查图片引用、构建静态站点
npm run docs:dev       # 本地热更新预览
```

## 从源码构建

需要 Xcode 26.2 及以上和 Homebrew。

```sh
brew install xcodegen swiftlint
git clone git@github.com:hubo1989/TransFrame2.git && cd TransFrame2
xcodegen generate                      # 生成 TransFrame2.xcodeproj（已提交；修改 project.yml 后需重新生成）
Scripts/build.sh Debug                 # → build/Products/Debug/TransFrame 2.app
open "build/Products/Debug/TransFrame 2.app"
```

Debug 构建使用 `com.transframe.v2.dev`，不会影响已安装的正式版。若希望重新构建后 macOS 隐私授权仍然保留，
可用 `Scripts/dev-sign.sh` 以 Apple Development 身份签名 Debug 构建。

测试与质量门禁见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 架构（CodeGraph）

模块依赖方向由 CI 中的 `Scripts/check-deps.sh` 强制校验（SPEC §01 §2.1）。

![TransFrame 2 CodeGraph 架构图](Docs/assets/architecture.svg)

## 目录结构

```
App/                     组装根、路由、Info.plist、资源
Packages/TransFrameKit/  应用本体，本地 Swift Package（25 个 target）
  TFDomain               模型、协议、错误 —— 不依赖任何框架
  TFPipelines            会话、渲染计划、识别 / 翻译 / 导出流程
  TF*Infra               适配层：截图、识别、翻译、AI、渲染、持久化、系统、网络、上传
  TFDesignSystem         设计令牌、控件、悬停提示、Toast
  TFWorkspaceUI          画布、标注编辑器与工具栏、结果抽屉
  *Feature               截图、编辑器、钉图、文字翻译、历史、设置、引导、菜单栏、关于、取色
AppUITests/              启动冒烟测试
Scripts/                 构建、测试、门禁、本地化、性能、签名
Docs/                    对齐状态、手动走查与共享素材
docs-site/               双语 VitePress 文档站
SPEC.md                  架构与验收规范（权威）
```

## 许可证

[MIT](LICENSE)
