---
layout: home

hero:
  name: TransFrame 2
  text: 一键截图、标注、识别与翻译。
  tagline: 按下快捷键的瞬间冻结屏幕 —— 在冻结画面上框选、标注、打码，并就地识别或翻译，macOS 原生。
  image:
    src: /assets/showcase-ocr-translate.png
    alt: TransFrame 2 截图画面上的原位识别与翻译
  actions:
    - theme: brand
      text: 快速开始
      link: /zh-CN/guide/getting-started
    - theme: alt
      text: 下载
      link: https://github.com/hubo1989/TransFrame2/releases/latest
    - theme: alt
      text: English
      link: /

features:
  - icon: ❄️
    title: 一帧冻结，全部显示器
    details: 按下快捷键时所有显示器同时冻结（视频和菜单都会停住），你在真实像素上框选、标注和打码。
  - icon: 🔤
    title: 原位 OCR 与翻译
    details: 框选停稳后 Apple Vision 本机静默预跑；结果可以显示在 1:1 等高抽屉里、画在图上，或直接进剪贴板。
  - icon: 📝
    title: Markdown 导出
    details: 按 M 在后台把截图转成结构化 Markdown —— 多栏阅读顺序、标题、列表、代码块与表格。
  - icon: 🧩
    title: 本地 ONNX PaddleOCR
    details: 进程内运行 PP-OCRv5 模型，按需下载并校验 SHA-256。无需 Python 与 pyenv，应用本体约 11 MB。
  - icon: ✨
    title: 任意应用中的文字
    details: 翻译任意应用中选中的文字、把译文写回原处，或用可配置的全局快捷键就地润色。
  - icon: 🔒
    title: 默认隐私优先
    details: 任何内容发往云端引擎之前，先在本机检测并遮蔽敏感信息。没有遥测，不需要账号。
---

## 核心能力展示

**极速 1:1 识别与翻译对照** —— 框选停稳即本机静默预跑 Apple Vision，搭配 1:1 等高贴边结果抽屉、原位覆盖译文与自动复制剪贴板。

![极速 1:1 识别与翻译对照](/assets/showcase-ocr-translate.png)

**一帧冻结：标注、智能隐私打码与美化** —— 13 种原生标注工具（含聚光灯与 2× 放大镜）、本机自动隐私打码、对象擦除、原图改字、渐变与社媒画布预设，以及可以直接拖出 PNG 的 Quick Access 悬浮预览条。

![标注、智能马赛克、放大镜与美化](/assets/showcase-annotate-beautify.png)

**内置原生 ONNX（零 Python）与后台高精度 Markdown 导出** —— 进程内集成 `PP-OCRv5_mobile` / `PP-OCRv5_server` ONNX Runtime，按需下载并校验 SHA-256；按 `M` 后台还原多栏排版、表格与代码块，不打断当前工作。

![内置原生 ONNX 与后台高精度 Markdown 导出](/assets/showcase-markdown-onnx.png)

## 整体架构

![TransFrame 2 架构图](/assets/architecture.svg)

## 从这里开始

- [安装与首次启动](/zh-CN/guide/getting-started) —— 下载、权限与首次引导。
- [截图与标注](/zh-CN/guide/capture-annotate) —— 全部截图模式、13 种标注工具、图上精修与美化。
- [OCR 与 Markdown 导出](/zh-CN/guide/ocr-markdown) —— 引擎、按需下载模型与自定义模型目录。
- [翻译与文本润色](/zh-CN/guide/translate-polish) —— 引擎链、对比模式与任意应用中的文字。
- [快捷键速查](/zh-CN/guide/shortcuts) —— 完整参考。
- [隐私与安全](/zh-CN/guide/privacy) —— 哪些数据留在本机，哪些不会。
- [常见问题](/zh-CN/guide/faq) —— 高频问题。
