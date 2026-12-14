# TransFrame 2

**Screenshot, annotate, recognize and translate — in one keystroke, on macOS.**

TransFrame 2 is a menu-bar app that freezes your screen the moment you press the shortcut, lets you select, mark up and
redact right on the frozen pixels, and recognizes or translates the text in place. It is a ground-up rebuild of TransFrame 1.x
and installs as a separate app (`com.transframe.v2`) that runs side by side with 1.x; it does not import 1.x settings, keys or
history.

[简体中文](README.zh-CN.md) · **[Documentation](https://hubo1989.github.io/TransFrame2/)** · [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

> **[Download the latest release](https://github.com/hubo1989/TransFrame2/releases/latest).** Please report issues on GitHub.
>
> 📖 **Documentation site — <https://hubo1989.github.io/TransFrame2/>**: install and permissions, capture and annotation,
> OCR and Markdown export, translation and text polish, the full shortcut reference, privacy, FAQ and the changelog, in
> English and 简体中文.

## Requirements

- macOS 15 Sequoia or later, Apple Silicon or Intel (universal build).
- macOS 26 adds Apple Translation, structured document recognition and Apple Foundation Models; everything else works on 15.
- Permissions: **Screen Recording** (capture) and **Accessibility** (text translation, text polish and global shortcuts). The
  first-run guide walks you through both.

## Install

1. Download `TransFrame-2-<version>.dmg` from [Releases](https://github.com/hubo1989/TransFrame2/releases).
2. Open it and drag **TransFrame 2** into **Applications**.
3. Start it from Applications. A menu-bar icon appears and the guide asks for the two permissions.

Builds are signed with a Developer ID and notarized. The disk image is about 11 MB: the ONNX Runtime and the PaddleOCR models
are **downloaded on demand** the first time you use a local Paddle engine, so nothing bulky ships inside the app.

### First launch: permissions

The first-run guide has three steps — welcome, permissions, done — and you can skip a permission and grant it later in
**System Settings › Privacy & Security**.

| Permission | Why it is needed |
| --- | --- |
| **Screen Recording** | Freezing and capturing the screen. Without it, no capture mode works. |
| **Accessibility** | Reading the selected text in other apps (`⇧⌘Y`, `⇧⌘I`, `⇧⌘P`), writing the result back, and registering global shortcuts. |

If you add a permission later, quit and reopen the app so macOS applies the new grant.

### Where to find the app

TransFrame 2 is always visible in **Command+Tab (`⌘⇥`)** and in the **Dock**, and it keeps its **menu-bar icon**. All three
are entry points: the menu bar lists every capture mode, text translation and polish, color picker, history and settings;
activating the app from the Dock or `⌘⇥` with no visible window opens **Settings**.

### Updates

Updates arrive through Sparkle — **menu bar › About TransFrame 2 › Check for Updates…**. The app reads the signed appcast
published with every release. Since 0.0.006 the update feed may follow cross-origin HTTPS redirects (the feed is served
through GitHub's release redirect) while sensitive headers are stripped on an origin change, so a current build no longer
reports "temporarily unable to check for updates" when you already run the latest version.

## Feature Showcase

**Instant 1:1 OCR & Translation** — On-device Apple Vision pre-runs silently once your selection settles (~1.4 ms P50 at click time on 1080p), paired with a 1:1 full-height results drawer, in-place overlay toggle, and auto-copy to clipboard:

![Instant 1:1 OCR and translation with Apple Vision pre-run](Docs/assets/showcase-ocr-translate.png)

**One-Freeze Annotate, Smart Mosaic & Beautify** — 13 native tools (including spotlight & 2× magnifier), automatic on-device privacy
redaction, object erase and click-to-edit text on images, gradient/social canvas presets, and a Quick Access preview bar you can
drag PNGs out of:

![One-freeze annotate, smart mosaic, magnifier and beautify](Docs/assets/showcase-annotate-beautify.png)

**Built-in native ONNX (zero Python) + background high-accuracy Markdown export** — In-process `PP-OCRv5_mobile` /
`PP-OCRv5_server` ONNX Runtime, downloaded on demand and verified by SHA-256; press `M` to rebuild multi-column layout, tables
and code blocks in the background without interrupting your work:

![Native ONNX and background Markdown export](Docs/assets/showcase-markdown-onnx.png)

## Features

### Capture
- **Region** (`⇧⌘4`), **full display under the pointer** (`⇧⌘3`), **capture then translate** (`⇧⌘T`), **delayed capture** (3 / 5 /
  10 s, cancellable) and **scrolling capture**. Every display freezes the moment you press the shortcut, video and menus included;
  Finder desktop icons can be hidden during capture.
- **Window detection**: highlights the topmost window under the pointer, click to select, double-click to copy the image to the
  clipboard. `Tab` cycles overlapping windows, `Space` switches to a free selection. Click outside the selection or press `Esc`
  to leave capture. Can be turned off in **Settings › General › Capture**.
- **Precision helpers**: fixed ratio presets (`1:1`, `4:3`, `16:9`, `9:16`), an on-screen pixel ruler, and a post-capture
  **Quick Access preview bar** you can drag a PNG out of.
- Arrow keys move the selection (Shift = 10 pt, Option resizes), `C` copies the HEX color under the pointer, `Enter` or ⌘C copies
  and closes, ⌘S saves, `P` pins, `T` translates, `M` exports Markdown, `Esc` steps back.

### Annotate
- Thirteen tools: rectangle, ellipse, line, arrow, freehand, highlight, mosaic, text, numbered labels, privacy redaction, callouts, **spotlight**, and **2× magnifier** (preserving privacy redactions) —
  directly on the frozen screen or in the editor. Letter keys pick tools, digits 1–9 follow the toolbar order, ⌘ keeps squares,
  circles and 45° lines.
- **Retouch on the image** — local **object erase** (edge-pixel inpainting for solid/gradient backgrounds) and **click-to-edit text** powered by on-device Apple Vision, both undoable and exported cleanly.
- **Every button explains itself**: hover for its name, shortcut and a one-line how-to — also over the full-screen capture overlay and results drawer.
- **Style bar** for the current tool or selection: palette, screen color picker, system colors, line width, text size, mosaic
  strength, fill and fill color. A new annotation stays selected, so you can adjust it straight away; changing a style touches only
  that property, and one slider drag is one undo step.
- Move, resize and re-aim (callout pointers too), nudge with the arrow keys, delete with ⌫, 50-step undo.
- **Beautify & stitch** — frame images with rounded corners, soft shadows, gradient or dot-grid backgrounds, and social canvas presets (`1080×1080`, `1080×1350`, `1080×1920`), or stitch multiple images horizontally, vertically, or in a grid.
- **Smart mosaic** scans the image on this Mac, lights up what it found, pixelates it in one undoable step and tells you how many
  areas it covered — or that nothing private was found.

### Recognize, translate & export Markdown
- **Fast on-device OCR** — **Apple Vision** (default) with silent on-device pre-run after selection settles so clicking Recognize feels instant, **Apple Document Recognition** on macOS 26, and built-in in-process **ONNX Runtime PaddleOCR (`PP-OCRv5_mobile`)** with on-demand SHA-256 verified downloads (no Python setup needed), plus the PaddleOCR cloud endpoint and vision models (OpenAI-compatible, Claude, Gemini or local).
- **On-demand runtime** — the ONNX Runtime 1.31.0 library and the models are downloaded on first use into
  `~/Library/Application Support/TransFrame2/` and loaded with `dlopen`, which keeps the app itself at about 11 MB.
  **Settings › Engines › PaddleOCR** shows the model status, the **Fast / Accurate** mode, and a **Local model folder
  (accurate mode)** with **Browse…** to point at your own directory and **Reset to Default Directory** to go back; the status
  refreshes automatically when the folder changes.
- **In-place OCR & translation** — the results drawer sits next to the selection at the same height, a sweeping scan light plays
  over the selection while recognition or translation runs, the footer shows the recognition time, and results can be copied
  automatically (**Settings › General › Auto-Copy**). Recognized lines are also selectable right on the image: hover to
  highlight, click or drag to select, ⌘C to copy, right-click for *Copy Line* / *Copy All* / *Translate*. Translations can be
  drawn on the image — below the original, in place of it, or automatically (**Settings › General › Translation on Images**).
- **Background Markdown export** — press `M` from the capture toolbar or results drawer to run high-accuracy Markdown conversion in the background via local `PP-OCRv5_server` ONNX (reconstructing multi-column reading order, headings, lists, code blocks, and tables) or a Cloud VLM (with local privacy redaction), without blocking your workflow.
- **Translation** with Apple Translation, MTranServer, OpenAI-compatible engines (several instances), Claude, Gemini, Google, DeepL
  or Baidu — as a fallback chain of up to five engines, or 2–4 engines side by side without re-translating.
- Lines already in the target language are left alone: they are not sent to any engine and no duplicate "translation" is drawn.

### Text anywhere
- `⇧⌘Y` translates the selected text in any app; `⇧⌘I` translates it and writes it back, verifying the target first and falling
  back to paste with the clipboard restored.
- `⇧⌘P` — **Polish and Replace Selection** — rewrites the selected text in place with the AI engine from **Settings › AI**,
  without translating it. The action and its current shortcut appear in the menu bar; when no AI engine is available the item is
  disabled and says why.
- All three are configurable in **Settings › Shortcuts**.

### Editor, pins and history
- Non-destructive crop, PNG / JPEG / HEIC export, upload to PicGo, Aliyun OSS, Tencent COS or Qiniu Kodo.
- Pins float above other windows with scroll zoom (25–400 %), ⌥-scroll opacity, click-through and keep-on-top.
- Searchable translation history with favorites, JSON / CSV / Markdown export and optional on-device semantic search; a separate color history (`⌃⌘C` picks a color anywhere) with HEX, RGB, SwiftUI and CSS OKLCH copy formats.

### AI (all optional)
- Structure-preserving recognition (tables, formulas, code), smart actions (copy a table as Markdown/CSV, open a link, add a
  calendar event), a glossary that remembers your corrections, tone rewriting and content-based file naming — on supported
  systems using the on-device foundation model.

### Privacy
- Anything sent to a cloud engine is first checked on this Mac and sensitive content (API keys, private keys, card and ID
  numbers, passwords, e-mail addresses, phone numbers) is masked; your own redactions are always burned into the image.
- No telemetry, no account. API keys live in the macOS keychain.

### Interface
- Ten interface languages (English, 简体中文, Deutsch, Español, Français, Italiano, 日本語, 한국어, Português, Русский), switchable
  in **Settings › General › Interface**.
- Hover hints on every control, VoiceOver labels, Liquid Glass on macOS 26, and a light app icon variant for dark mode.

## Keyboard shortcuts

| Action | Default |
|---|---|
| Capture region | `⇧⌘4` |
| Capture full screen (display under the pointer) | `⇧⌘3` |
| Capture, then translate | `⇧⌘T` |
| Translate selected text | `⇧⌘Y` |
| Translate and insert | `⇧⌘I` |
| Polish and replace selection | `⇧⌘P` |
| Pick a color | `⌃⌘C` |
| Open image | `⌘O` |
| Translation history | `⇧⌘H` |
| Settings | `⌘,` |

All global shortcuts can be changed in **Settings › Shortcuts**; a shortcut already used by another action is rejected.

| While capturing | |
|---|---|
| Copy and close | `Enter`, `⌘C` |
| Save | `⌘S` |
| Pin | `P` |
| Translate (the **T** button) | `T` |
| Export Markdown | `M` |
| Copy the HEX color under the pointer | `C` |
| Cycle windows / free selection | `Tab` / `Space` |
| Undo / redo | `⌘Z` / `⇧⌘Z` |
| Step back (text → results → tool → close) | `Esc` |

| While editing | |
|---|---|
| Tools | `R O L A D H M T N X B G U E`, `1`–`9` |
| Crop / pin | `C` / `P` |
| Apply crop or copy and close | `Enter` |
| Undo / redo | `⌘Z` / `⇧⌘Z` |
| Step back | `Esc` |

In the capture overlay `T`, `P`, `C` and `M` are reserved for actions, so the Text and Mosaic tools are picked with `8` and `7`.
The complete reference — including in-place text, pins and the annotation tool table — is on the
[documentation site](https://hubo1989.github.io/TransFrame2/guide/shortcuts).

## Documentation

The bilingual documentation site lives in [`docs-site/`](docs-site) (VitePress) and is published to GitHub Pages by
[`.github/workflows/docs.yml`](.github/workflows/docs.yml) whenever `docs-site/**` or `Docs/assets/**` changes on `main`.

```sh
cd docs-site
npm ci
npm run docs:build     # syncs Docs/assets + CHANGELOG.md, checks image references, builds the static site
npm run docs:dev       # local preview with hot reload
```

## Build from source

You need Xcode 26.2 or later and Homebrew.

```sh
brew install xcodegen swiftlint
git clone git@github.com:hubo1989/TransFrame2.git && cd TransFrame2
xcodegen generate                      # TransFrame2.xcodeproj (committed; regenerate after editing project.yml)
Scripts/build.sh Debug                 # → build/Products/Debug/TransFrame 2.app
open "build/Products/Debug/TransFrame 2.app"
```

Debug builds use the bundle ID `com.transframe.v2.dev`, so they never touch an installed release. To keep macOS privacy
permissions across rebuilds, sign the Debug build with your Apple Development identity: `Scripts/dev-sign.sh`.

Tests and quality gates are described in [CONTRIBUTING.md](CONTRIBUTING.md).

## Architecture (CodeGraph)

Module dependency directions are enforced in CI by `Scripts/check-deps.sh` (SPEC §01 §2.1).

![TransFrame 2 CodeGraph Architecture](Docs/assets/architecture.svg)

## Project layout

```
App/                     composition root, routing, Info.plist, assets
Packages/TransFrameKit/  the app as a local Swift package (25 targets)
  TFDomain               models, protocols, errors — no framework dependencies
  TFPipelines            sessions, rendering plans, recognition / translation / export workflows
  TF*Infra               adapters: capture, recognition, translation, AI, rendering, persistence, system, network, upload
  TFDesignSystem         tokens, controls, hover hints, toasts
  TFWorkspaceUI          canvas, annotation editor and toolbars, results drawer
  *Feature               capture, editor, pins, text translation, history, settings, onboarding, menu bar, about, color
AppUITests/              launch smoke
Scripts/                 build, tests, gates, localization, performance, signing
Docs/                    parity status, manual walkthroughs and shared assets
docs-site/               the bilingual VitePress documentation site
SPEC.md                  the architecture and acceptance specification (authoritative)
```

## License

[MIT](LICENSE)
