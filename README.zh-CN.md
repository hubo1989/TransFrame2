# TransFrame 2

**在 macOS 上一键截图、标注、识别与翻译。**

TransFrame 2 是一款菜单栏应用：按下快捷键的瞬间冻结屏幕，直接在冻结画面上框选、标注、打码，并就地识别或翻译其中的文字。
它是 TransFrame 1.x 的全新重写版，以独立应用（`com.transframe.v2`）安装，可与 1.x 同时运行，不导入 1.x 的设置、密钥和历史。

[English](README.md) · [更新日志](CHANGELOG.md) · [参与贡献](CONTRIBUTING.md) · [安全](SECURITY.md)

> **[下载最新版](https://github.com/hubo1989/TransFrame2/releases/latest)。** 遇到问题请在 GitHub 提交 Issue。

## 系统要求

- macOS 15 Sequoia 及以上，Apple 芯片与 Intel 通用。
- macOS 26 额外提供 Apple 翻译、结构化文档识别和 Apple 基础模型；其余功能在 15 上都可用。
- 权限：**屏幕录制**（截图）和**辅助功能**（划词翻译与全局快捷键），首次启动的引导会逐步带你开启。

## 安装

1. 从 [Releases](https://github.com/hubo1989/TransFrame2/releases) 下载 `TransFrame-2-<版本号>.dmg`。
2. 打开后把 **TransFrame 2** 拖进「应用程序」。
3. 从「应用程序」启动，菜单栏出现图标，引导窗口会请求上面两项权限。

安装包使用 Developer ID 签名并经过 Apple 公证。更新通过 Sparkle 推送（关于窗口 › 检查更新…）。

## 实机界面截图

| 1:1 贴边结果抽屉与识别耗时 | 识别中扫描光效动画 |
|---|---|
| ![1:1 贴边结果抽屉与识别耗时](Docs/assets/results-drawer-1to1.png) | ![选区识别扫描光效](Docs/assets/scan-effect.png) |

| 原生 ONNX PaddleOCR 与 Markdown 导出设置 | 后台 Markdown 导出悬浮进度/完成横幅 |
|---|---|
| ![PP-OCRv5_mobile 与 PP-OCRv5_server ONNX 设置页](Docs/assets/settings-paddle-onnx.png) | ![后台 Markdown 导出悬浮横幅](Docs/assets/markdown-export-banner.png) |

## 功能

### 截图
- **区域截图**（⌘⇧4）、**指针所在显示器全屏**（⌘⇧3）、**截图后翻译**（⌘⇧T）、**延时截图**（3 / 5 / 10 秒，可取消）和**滚动长截图**。按下快捷键时所有显示器同时冻结，视频和菜单都会停住；可选在截图时隐藏 Finder 桌面图标。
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
- **极速本地 OCR**：默认使用 **Apple Vision**，框选停稳后自动本机静默预跑，点击识别几乎零等待；内置原生进程内 **ONNX Runtime PaddleOCR（`PP-OCRv5_mobile`）**，按需下载并校验 SHA-256（无需安装 Python），同时支持 Paddle 云端与视觉大模型（OpenAI 兼容、Claude、Gemini、本地模型）。
- **后台高精度 Markdown 导出**：在截图工具栏或结果抽屉按 `M`，即可在后台异步转出结构化 Markdown（不阻塞当前操作），支持本地 `PP-OCRv5_server` ONNX（纯 Swift 几何还原多栏阅读顺序、标题、列表、代码块与表格）或云端 VLM（经本地隐私遮蔽），完成后在角落横幅一键复制或保存 `.md`。
- **翻译引擎**：Apple 翻译、MTranServer、OpenAI 兼容（可配置多个实例）、Claude、Gemini、Google、DeepL、百度；
  最多 5 个引擎组成兜底链，或 2–4 个引擎并排对比、切换不重译。
- **1:1 贴边结果抽屉**：与选区等高并排展示（空间不足时自动翻边或贴边），识别/翻译期间在选区上播放扫描光效，底部显示识别耗时，支持完成后**自动复制到剪贴板**（可在「设置 › 通用 › 自动复制」中分别开关）；也可直接把译文画在图上（原文下方或替换原文）。
- 已经是目标语言的行保持原样：不发给任何引擎，图上也不会重复画一遍"译文"。

### 任意应用中的文字
- ⌘⇧Y 翻译任意应用中选中的文字；⌘⇧I 翻译后写回原处，写入前先核对目标，失败时改用粘贴并恢复剪贴板。

### 编辑器、钉图与历史
- 非破坏性裁剪，导出 PNG / JPEG / HEIC，上传到 PicGo、阿里云 OSS、腾讯云 COS 或七牛 Kodo。
- 钉图悬浮在其他窗口之上，滚轮缩放（25–400 %），⌥+滚轮调透明度，支持鼠标穿透和置顶。
- 翻译历史支持搜索、收藏、导出 JSON / CSV / Markdown 和可选的本机语义搜索；另有独立的取色历史（⌃⌘C 在任意位置取色），支持 HEX、RGB、SwiftUI 和 CSS OKLCH 格式复制。

### AI（全部可选）
- 保留结构的识别（表格、公式、代码）、智能操作（表格复制为 Markdown/CSV、打开链接、添加日程）、
  术语表「纠正并记住」、语气改写、按内容自动命名文件；在支持的系统上使用本机基础模型。

### 隐私
- 任何内容发往云端引擎之前，都会先在本机检测并遮蔽敏感信息（密钥、银行卡号、证件号、密码等）。你自己打的码始终会被烧录进图片。
  没有遥测，不需要账号。

### 界面
- 10 种界面语言（English、简体中文、Deutsch、Español、Français、Italiano、日本語、한국어、Português、Русский），即时切换。
  支持浅色/深色外观，macOS 26 上使用 Liquid Glass，全程提供 VoiceOver 标签。

## 默认快捷键

| 操作 | 快捷键 |
|---|---|
| 区域截图 | ⌘⇧4 |
| 全屏截图（指针所在显示器） | ⌘⇧3 |
| 截图后翻译 | ⌘⇧T |
| 翻译选中文字 | ⌘⇧Y |
| 翻译并插入 | ⌘⇧I |
| 屏幕取色 | ⌃⌘C |

都可以在「设置 › 快捷键」中修改。如果与 TransFrame 1.x 或系统快捷键冲突，应用会提示并引导你修改。

| 截图或编辑时 | |
|---|---|
| 复制并关闭 | `回车`、⌘C |
| 保存 | ⌘S |
| 钉图 | `P` |
| 翻译（截图中）/ 裁剪（编辑器中） | `T` / `C` |
| 选择工具 | `R O L A D H M T N X B`、`1`–`9` |
| 撤销 / 重做 | ⌘Z / ⇧⌘Z |
| 逐级退出（文字 → 选中 → 工具 → 关闭） | `Esc` |

## 从源码构建

需要 Xcode 26.2 及以上和 Homebrew。

```sh
brew install xcodegen swiftlint
git clone git@github.com:hubo1989/TransFrame2.git && cd TransFrame2
xcodegen generate                      # 生成 TransFrame2.xcodeproj（已提交；修改 project.yml 后需重新生成）
Scripts/build.sh Debug                 # → build/Products/Debug/TransFrame 2.app
open "build/Products/Debug/TransFrame 2.app"
```

Debug 版的 bundle ID 是 `com.transframe.v2.dev`，不会影响已安装的正式版。想让系统隐私权限在重新构建后保留，
用你的 Apple Development 身份签名 Debug 版：`Scripts/dev-sign.sh`。

测试与质量门禁见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 架构图（CodeGraph）

基于 CodeGraph 对当前代码库的索引统计（`201` 个文件、`7,579` 个符号节点、`18,621` 条依赖与调用边），各层依赖方向由 CI 门禁 `Scripts/check-deps.sh` 强制约束（SPEC §01 §2.1）：

```mermaid
flowchart TB
  App["App（164 节点）\nCompositionRoot · AppCoordinator · AppDelegate"]

  subgraph Features["业务功能层（10 个模块 · 1,079 节点）"]
    F1["CaptureFeature (347) · SettingsFeature (269)\nEditorFeature (92) · HistoryFeature (87) · PinFeature (73)\nOnboarding · MenuBar · TextTranslation · About · Color"]
  end

  subgraph UI["共享 UI 与多语言（3 个模块 · 1,464 节点）"]
    U1["TFWorkspaceUI (494)\nTFDesignSystem (332) · TFLocalization (638)"]
  end

  subgraph Pipelines["工作流与管线层（643 节点）"]
    P1["TFPipelines\nSessionStore · RenderPlanner · Recognition · Translation\nBackgroundMarkdownExport · PrivacyGuard · ScrollCapture"]
  end

  subgraph Infra["基础设施适配层（9 个模块 · 842 节点）"]
    I1["TFRecognitionInfra (299) · TFPersistenceInfra (115)\nTFSystemInfra (112) · TFTranslationInfra (90) · TFRenderInfra (89)\nTFNetworkInfra (55) · TFCaptureInfra (34) · TFAIInfra (28) · TFUploadInfra (20)"]
  end

  Native["CONNXOCR + onnxruntime.xcframework（40 节点）\n进程内 C++ DBNet / CTC · arm64 + x86_64"]
  Domain["TFDomain（1,698 节点）\n纯 Swift 领域模型 · 协议 · GeometricMarkdownBuilder · 错误定义"]

  App -->|"装配 (45 边)"| Features
  App -->|"装配 (40 边)"| UI
  App -->|"装配 (46 边)"| Pipelines
  App -->|"装配 (70 边)"| Infra
  Features -->|"451 边"| UI
  Features -->|"347 边"| Domain
  UI -->|"166 边"| Domain
  Pipelines -->|"481 边"| Domain
  Infra -->|"448 边"| Domain
  Infra -->|"11 边"| Native
```

## 许可证

[MIT](LICENSE)
