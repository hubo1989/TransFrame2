# Install & First Launch

TransFrame 2 is a menu-bar app that freezes your screen the moment you press the shortcut, lets you select, mark up and
redact right on the frozen pixels, and recognizes or translates the text in place. It is a ground-up rebuild of
TransFrame 1.x and installs as a separate app (`com.transframe.v2`) that runs side by side with 1.x; it does not import
1.x settings, keys or history.

## Requirements

- macOS 15 Sequoia or later, Apple Silicon or Intel (universal build).
- macOS 26 adds Apple Translation, structured document recognition and Apple Foundation Models; everything else works on 15.
- Permissions: **Screen Recording** (capture) and **Accessibility** (text translation, text polish and global shortcuts).

## Install

1. Download `TransFrame-2-<version>.dmg` from [Releases](https://github.com/hubo1989/TransFrame2/releases/latest).
2. Open it and drag **TransFrame 2** into **Applications**.
3. Start it from Applications. A menu-bar icon appears and the first-run guide asks for the two permissions.

Builds are signed with a Developer ID and notarized. The disk image is about 11 MB — the ONNX Runtime and the PaddleOCR
models are downloaded on demand the first time you use them, so nothing bulky ships inside the app
(see [OCR & Markdown export](/guide/ocr-markdown)).

## Where to find the app

TransFrame 2 is always visible in **Command+Tab (`⌘⇥`)** and in the **Dock**, and it keeps its **menu-bar icon**. All three
are entry points:

- **Menu bar** — every capture mode, text translation and polish, color picker, image opening, collage, history, settings.
- **Dock / ⌘⇥** — activate the app; if no window is visible, **Settings** opens.
- **Menu bar › Settings… (`⌘,`)** — ten pages: General, Engines, Prompts, Languages, Shortcuts, Annotations, Privacy, AI,
  Glossary and Image Hosting.

## First launch: permissions

The first-run guide has three steps — welcome, permissions, done — and you can skip a permission and grant it later in
**System Settings › Privacy & Security**.

| Permission | Why it is needed |
| --- | --- |
| **Screen Recording** | Freezing and capturing the screen. Without it, no capture mode works. |
| **Accessibility** | Reading the selected text in other apps for `⌘⇧Y` / `⌘⇧I` / `⌘⇧P`, writing the result back, and registering global shortcuts. |

If you add the permission later, quit and reopen the app so macOS applies the new grant.

## Updates

Updates arrive through Sparkle. Open **menu bar › About TransFrame 2 › Check for Updates…**.

- The app follows the signed appcast published with every release on GitHub.
- Since 0.0.006 the update feed may follow cross-origin HTTPS redirects (the feed is served through GitHub's release
  redirect), and sensitive headers are stripped when the origin changes — so a current build no longer reports
  "temporarily unable to check for updates" when you are already on the latest version.

## Languages

The interface ships in ten languages: English, 简体中文, Deutsch, Español, Français, Italiano, 日本語, 한국어, Português and
Русский. Choose one in **Settings › General › Interface › Language**; system panels such as file dialogs and the update
window follow the system language.

## Next

- [Capture & annotate](/guide/capture-annotate)
- [OCR & Markdown export](/guide/ocr-markdown)
- [Keyboard shortcuts](/guide/shortcuts)
