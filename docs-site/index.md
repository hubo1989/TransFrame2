---
layout: home

hero:
  name: TransFrame 2
  text: Screenshot, annotate, recognize and translate.
  tagline: One keystroke freezes your screen — mark up, redact, recognize and translate in place, on macOS.
  image:
    src: /assets/showcase-ocr-translate.png
    alt: TransFrame 2 capture overlay with in-place OCR and translation
  actions:
    - theme: brand
      text: Get Started
      link: /guide/getting-started
    - theme: alt
      text: Download
      link: https://github.com/hubo1989/TransFrame2/releases/latest
    - theme: alt
      text: 简体中文
      link: /zh-CN/

features:
  - icon: ❄️
    title: One freeze, every display
    details: Every display freezes the instant you press the shortcut — video and menus included — so you select, annotate and redact on real pixels.
  - icon: 🔤
    title: In-place OCR & translation
    details: Apple Vision pre-runs silently once the selection settles; results appear in a 1:1 side-by-side drawer, on the image itself, or in the clipboard.
  - icon: 📝
    title: Markdown export
    details: Press M to convert a screenshot into structured Markdown in the background — multi-column order, headings, lists, code blocks and tables.
  - icon: 🧩
    title: Local ONNX PaddleOCR
    details: In-process PP-OCRv5 models with SHA-256 verified on-demand downloads. No Python, no pyenv — the app itself stays around 11 MB.
  - icon: ✨
    title: Text anywhere
    details: Translate the selection in any app, write the translation back, or polish the text in place with a configurable global shortcut.
  - icon: 🔒
    title: Private by default
    details: Sensitive content is detected and masked on this Mac before anything reaches a cloud engine. No telemetry, no account.
---

## See it in action

**Instant 1:1 OCR & translation** — on-device Apple Vision pre-runs once your selection settles, paired with a 1:1 full-height results drawer, an in-place overlay toggle and auto-copy to the clipboard.

![Instant 1:1 OCR and translation with Apple Vision pre-run](/assets/showcase-ocr-translate.png)

**One-freeze annotate, smart mosaic & beautify** — 13 native tools (including spotlight and a 2× magnifier), automatic on-device privacy redaction, object erase, click-to-edit text on images, gradient and social canvas presets, and a Quick Access preview bar you can drag PNGs out of.

![Annotate, smart mosaic, magnifier and beautify](/assets/showcase-annotate-beautify.png)

**Native ONNX (no Python) & background Markdown export** — in-process `PP-OCRv5_mobile` / `PP-OCRv5_server` on ONNX Runtime, downloaded on demand and verified by SHA-256; press `M` to rebuild multi-column layout, tables and code blocks without interrupting your work.

![Native ONNX and background Markdown export](/assets/showcase-markdown-onnx.png)

## How it fits together

![TransFrame 2 architecture](/assets/architecture.svg)

## Start here

- [Install & first launch](/guide/getting-started) — download, permissions and the first-run guide.
- [Capture & annotate](/guide/capture-annotate) — every capture mode, the 13 annotation tools, retouch and beautify.
- [OCR & Markdown export](/guide/ocr-markdown) — engines, on-demand model downloads and custom model directories.
- [Translation & polish](/guide/translate-polish) — engine chains, comparison mode, and text anywhere.
- [Keyboard shortcuts](/guide/shortcuts) — the complete reference.
- [Privacy & security](/guide/privacy) — what stays on your Mac and what does not.
- [FAQ](/guide/faq) — common questions.
