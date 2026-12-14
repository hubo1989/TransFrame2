# 常见问题

## 需要安装 Python 或 pyenv 吗？

不需要。从 0.0.005 起，本地 PaddleOCR 引擎在进程内通过 ONNX Runtime 运行，不安装任何外部组件，也不会动你的 Python 环境。

## 为什么下载包只有约 11 MB？

应用没有打包 ONNX Runtime 与 PaddleOCR 模型。首次使用本地 Paddle 引擎时按需下载并校验 SHA-256。
详见 [OCR 与 Markdown 导出](/zh-CN/guide/ocr-markdown)。

## 「检查更新」提示暂时无法检查 —— 我是不是最新版？

从 0.0.006 起，更新源允许跨源 HTTPS 重定向（appcast 通过 GitHub Release 跳转提供），并在跨源时剥离敏感请求头，
因此已是最新版本时不会再误报「暂时无法检查更新」。如果仍然失败，请检查网络或代理 —— 更新源为
`https://github.com/hubo1989/TransFrame2/releases/latest/download/appcast.xml`。

## TransFrame 2 会出现在 Command+Tab 和 Dock 里吗？

会，从 0.0.006 起始终出现，菜单栏图标也保留。在没有可见窗口时重新打开应用会打开 **设置**。

## 可以和 TransFrame 1.x 同时使用吗？

可以。它是独立应用（`com.transframe.v2`），不导入 1.x 的设置、密钥和历史。

## macOS 15 和 macOS 26 有什么区别？

macOS 26 额外提供 Apple 翻译、结构化文档识别和 Apple 基础模型。其余功能 —— 截图、标注、Apple Vision OCR、
本地 ONNX PaddleOCR、云端引擎、Markdown 导出 —— 在 macOS 15 上都可用。

## 模型存在哪里？可以用自己的吗？

默认位置：

- 模型：`~/Library/Application Support/TransFrame2/Models/paddle-onnx/`
- ONNX Runtime：`~/Library/Application Support/TransFrame2/Runtime/onnxruntime-1.31.0/<arch>/`

使用自己的目录：**设置 › 引擎 › PaddleOCR › 浏览…**；**恢复默认目录** 可回到默认位置。
目录中的文件必须使用预期文件名并通过 SHA-256 校验。

## 离线能用吗？

Apple Vision OCR 与本地 ONNX 引擎可以。云端引擎（以及云端 VLM Markdown 导出）需要联网；
Apple 翻译需要先下载对应的语言包。

## 为什么有些行没有翻译？

已经是目标语言的行会被有意跳过：不发给任何引擎，也不会在图上重复画一遍「译文」。

## 为什么「润色并替换选中文本」是灰的？

润色需要可用的 AI 生成引擎 —— 支持的系统上可使用本机基础模型，或使用你在 **设置 › AI › AI 引擎** 中配置的语言模型。
没有可用引擎时，菜单项保持禁用并给出说明。

## TransFrame 2 会收集数据吗？

没有遥测，也不需要账号。只有在你使用云端引擎时内容才会离开本机，并且会先经过本机隐私守卫 ——
详见 [隐私与安全](/zh-CN/guide/privacy)。

## 界面支持哪些语言？

简体中文、English、Deutsch、Español、Français、Italiano、日本語、한국어、Português、Русский
（**设置 › 通用 › 界面 › 界面语言**）。

## 如何反馈问题或参与贡献？

在 [GitHub](https://github.com/hubo1989/TransFrame2/issues) 提交 Issue；提交 PR 前请先阅读
[CONTRIBUTING.md](https://github.com/hubo1989/TransFrame2/blob/main/CONTRIBUTING.md)。
