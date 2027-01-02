# Changelog

All notable changes to TransFrame 2.

## 0.001.003 — 2027-01-02

- Relaunch immediately when clicking Restart after downloading an update (in both Settings → General → Updates and the status bar menu) instead of showing a second confirmation dialog.
- Unify and refine the layout across all 10 Settings pages: consistent 300 pt control column with left-aligned fields, split local loopback port and path rows, separate PaddleOCR and Markdown export sections, aligned sliders and shortcut conflict hints, and a larger default window (`820×640`).
- Replace all model ID inputs (translation engines, vision analysis providers, and privacy enhanced-detection override) with a unified searchable dropdown selector supporting multi-token filtering, custom model ID entry directly from the search text, suggested fallback presets, on-demand model fetching, and automatic cache invalidation when endpoints or API keys change.

## 0.001.002 — 2027-01-01

- Keep vision analysis model cards (OpenAI, Claude, Gemini, and local loopback) accessible in Settings → Engines → Recognition even when the active screenshot translation provider is Apple Vision, Vision Document, or PaddleOCR, with per-provider testing.
- Add an inline collapsible Endpoint and API key section in Settings → Privacy for remote enhancement providers (auto-expanding when credentials are missing or invalid), and load saved credentials before showing the Cloud VLM warning in Markdown export settings.

## 0.001.001 — 2027-01-01

- Add on-device face and avatar redaction (Vision) to privacy detection and smart mosaic, expand sensitive-text rules (JWT, Bearer tokens, credentialed database URLs), and detect all privacy categories in smart mosaic by default.
- Wire optional vision-model enhancement into smart mosaic with automatic fallback to on-device detection, reusing configured recognition analysis endpoints and credentials while allowing a specific provider and optional model override in Settings → Privacy.
- Burn existing user redactions into the cropped analysis input before smart mosaic and mask high-confidence on-device findings before sending screenshots to remote vision models.
- Restrict local analysis model endpoints to loopback (`http://127.0.0.1:<port><path>`) with port + optional path inputs that automatically normalize empty paths to `/v1`.

## 0.0.013 — 2026-12-31

- Stream validated translation batches to a temporary canvas preview, add selected-segment retranslation without replacing other results, and return annotation tools to selection after drawing unless locked.
- Keep partial retranslation scoped to the same engine in compare mode so unselected segments from another engine are not copied into a newly added comparison engine's results (#55, #56).
- Group secondary capture actions in a localized More actions menu while keeping primary actions and existing shortcuts visible.
- Align the status bar menu with macOS 27's text-only native style: remove the oversized icon on the Check for Updates row, align its label with neighboring rows, show trailing update status in muted monochrome text with a subtle status dot, preserve VoiceOver labels and failure toasts, and add native capsule hover highlighting. Clicking Check for Updates now opens Settings → General scrolled to the Updates section and runs an update check.
- Redesign Settings → General → Updates to match native macOS Settings rows: show the current/target version subtitle, monochrome status dot, standard action buttons (Check for Updates, Download Update, Restart), and a linear progress bar while downloading or preparing an update.

## 0.0.012 — 2026-12-25

- Add an inline check-for-updates icon to Settings → General → Updates and the status bar menu: it spins while checking, turns into a confirm mark when an update is found, fills a ring with the download progress, and asks to restart once the update is ready. The About window keeps Sparkle's standard update UI.
- Refine the inline update flow: the status bar update row now keeps the menu open and shows the check result, download progress and restart prompt in place; the idle icon is a check mark rather than a download arrow; every status bar menu row carries a minimal leading icon.
- Do less background work after each screenshot: the screen-content list is no longer re-fetched after every capture, and the silent text-recognition pre-run is skipped in Low Power Mode (Recognize still runs when you click it).
- Use less memory while editing: each canvas keeps at most two reusable render surfaces and frees them when it closes.
- Record per-stage capture timings (display layout, window list, screen content, display capture) for performance diagnosis.

## 0.0.010 — 2026-12-23

- Add in-context scrolling capture instructions and live alignment feedback, including recovery guidance when frames cannot be stitched.
- Use Sparkle's standard update flow for manual checks, eliminating duplicate appcast requests and re-entrant update sessions.
- Reuse Sparkle's localized update progress and result UI while retaining the localized update channel picker.
- Fix Sparkle delta updates in the release pipeline: the published `appcast.xml` now points at the delta file names GitHub actually stores (spaces become dots), and a release fails instead of publishing a feed whose download URLs do not resolve.

## 0.0.009 — 2026-12-22

- Improve scrolling capture stitching reliability so scrolled content is stitched accurately instead of only capturing the final screen.
- Retry Sparkle `appcast.xml` fetches on transient network errors, fall back to checking the GitHub latest release when the CDN is unreachable, and deduplicate concurrent update checks.
- Localize the whole update experience (menu entry, checking, up-to-date, failure and no-update states, channel picker, delta fallback notice, and release notes link) into every supported language.
- Add an update channel setting: `stable` follows GitHub Releases, `dev` also includes Pre-releases.
- Enable Sparkle binary delta updates (EdDSA-signed patches), falling back to a full download when a delta is unavailable.

## 0.0.008 — 2026-12-17

- Add configurable shortcuts for scrolling capture and allow live scrolling on the underlying window while scrolling capture is active.
- Improve dense-text in-place translation with adaptive layout planning and an interactive popover for cramped translated regions.
- Allow choosing any enabled translation engine and selecting source and target languages (including multi-select source languages) directly from translation views.
- Fix double-clicking inside the capture selection canvas so it copies the image to the clipboard and closes the selection overlay.

## 0.0.007 — 2026-12-15

- Fix the Settings main window surfacing after completing a screenshot and copying to the clipboard by restoring the previous frontmost application before closing capture overlays and activating only the overlay window during capture.
- Fix the Quick Access post-capture thumbnail clipping and overflow by scaling the preview cleanly inside a rounded floating frame.
- Keep floating capture feedback panels (Quick Access preview, toasts, and pinned screenshots) visible when restoring a previously hidden app state.
- Update READMEs and add the bilingual VitePress documentation site.

## 0.0.006 — 2026-12-13

- Always show TransFrame 2 in Command+Tab (`⌘⇥`) and the Dock, and open Settings when reopening the app with no visible windows.
- Fix "Check for Updates" falsely reporting unavailable by allowing cross-origin HTTPS redirects for the Sparkle update feed while stripping sensitive headers across origins.
- Add Browse and Reset buttons for the local Paddle model directory in Settings, automatically refreshing Paddle model status on change.
- Add a configurable global shortcut (`⌘⇧P` by default) for "Polish & Replace Selection" and display it in the menu bar.

## 0.0.005 — 2026-12-08

### Capture & Quick Access
- Add cancellable delayed capture (3, 5, and 10 s) and an option to hide Finder desktop icons during capture.
- Add fixed aspect ratio selection presets (`1:1`, `4:3`, `16:9`, `9:16`) and an on-screen pixel ruler.
- Add a post-capture Quick Access floating preview bar with drag-out PNG file promises.
- Improve scrolling capture: require the first frame to be ready before finishing, fix cancellation and window filtering, and keep stitching and editor handoff intact.

### Annotation, Retouch & Templates
- Add spotlight and 2× magnifier annotations (with move, resize, undo, and export; magnifier preserves privacy redactions).
- Add local object erase (edge-pixel inpainting for solid and gentle gradient backgrounds) and click-to-edit text on images via Apple Vision, both supporting undo and export.
- Add horizontal, vertical, and grid multi-image stitching, gradient and dot-grid backgrounds, and social media canvas presets (`1080×1080`, `1080×1350`, `1080×1920`).

### Recognition & Native ONNX PaddleOCR
- Replace Python `paddleocr` CLI subprocesses with in-process native ONNX Runtime (`PP-OCRv5_mobile`, universal `arm64` + `x86_64`) and SHA-256 verified on-demand model downloads—no Python or `pyenv` setup required.
- Tune the local ONNX runtime for CPU NEON with background warmup and automatic 12-minute idle session release.
- Speed up Apple Vision OCR with silent on-device pre-run after selection settles (never triggered for cloud engines), deferred style sampling, and lower outer overhead (clicking Recognize completes in ~1.4 ms P50 at 1080p and ~2.4 ms P50 at 4K when pre-run settles).

### Background Markdown Export
- Add asynchronous background Markdown export (`M` from the capture toolbar or results drawer), decoupled from real-time OCR.
- Support local `PP-OCRv5_server` ONNX (with pure Swift geometric reconstruction for multi-column layouts, headings, lists, code blocks, and tables) and Cloud VLM (with local privacy guard), complete with menu-bar progress/cancel controls and a corner banner for Copy Markdown / Save `.md`.

### Results Drawer, Auto-Copy & Color History
- Size the recognition and translation drawer 1:1 alongside the selected region at full height (instead of capping at 520 pt), flipping sides or hugging the visible edge when space is tight.
- Show a sweeping scan light effect over the selection while recognition or translation is running (respecting Reduce Motion).
- Enable floating hover hints on all top action icons and menus in the results drawer, and display recognition duration in the footer.
- Automatically copy recognition and translation results to the clipboard upon user-triggered completion, with separate toggles under Settings → General → Auto-Copy.
- Add SwiftUI and CSS OKLCH color formats with remembered preference and per-swatch format copy in Color History.

## 0.0.004

- Fix double-click to copy the image to the clipboard from the capture overlay and editor.
- Fix Translate and Insert in browser and Electron text fields by verifying the write and falling back to paste when needed.

## 0.0.003 — 2026-12-01

- Prepare Apple Vision in the background at launch and reduce repeated image processing when reading text from screenshots.
- Retry a failed Vision request once, with cancellation support.
- Reread clipped text around large-image tile boundaries and keep complete lines when merging the results.

## 0.0.002 — 2026-11-24

- Make the window under the pointer easier to see in region capture and use ScreenCaptureKit when Quartz returns no candidates.
- Prefer the top app window under the pointer when a floating system window covers the display.
- Double-click to copy a capture to the clipboard. Click outside the selected area or press Esc to close it.
- Give a double-click priority over automatic translation or scrolling when the first click selects a window.

## 0.0.1 — 2026-11-24

First preview of the rebuilt app. TransFrame 2 is a separate app (`com.transframe.v2`) that runs next to TransFrame 1.x and does
not migrate 1.x data. Requires macOS 15 or later (Apple Silicon and Intel).

### Capture
- Region, full screen of the display under the pointer, region-then-translate and scrolling capture; all displays freeze at the
  shortcut.
- Window detection: hover highlights the window, click selects it, double-click captures it; Tab cycles, Space frees the
  selection. New setting to turn it off (on by default).

### Annotation
- Eleven tools on the frozen screen and in the editor, letter and digit shortcuts, ⌘ constraints, 50-step undo.
- Hover hints with name, shortcut and a how-to on every toolbar control, including over the capture overlay.
- Inline style bar for the current tool or selection (palette, screen color picker, system colors, line width, text size, mosaic
  strength, fill and fill color, delete). New annotations stay selected; style changes touch only the edited property and one
  slider drag is one undo step.
- Arrow-key nudging, callout pointer handle, resize and move cursors, text editing without a ghost of the old text.
- Beautify draws rounded corners and a shadow inside a transparent margin (a white matte for JPEG).
- Smart mosaic shows a scan, lights up each area it found and reports "pixelated N areas" or "no private information found".

### Recognition and translation
- Apple Vision, PaddleOCR and vision models for recognition; Apple Translation, MTranServer, OpenAI-compatible, Claude, Gemini,
  Google, DeepL and Baidu for translation, as a fallback chain or side by side.
- Translations drawn on the image (below or replacing the original, automatic by default) or listed in the drawer.
- Lines already in the target language are not sent to engines and get no duplicate translation.
- Text translation and translate-and-insert in any app.

### Everything else
- Editor with non-destructive crop, PNG/JPEG/HEIC export, uploads to PicGo, OSS, COS and Kodo, pins, translation and color
  history with export and semantic search.
- Optional AI: structured recognition, smart actions, glossary "correct and remember", tone rewrite, content-aware file names.
- Local privacy guard before any cloud request; no telemetry.
- Interface in ten languages with instant switching; VoiceOver labels; Liquid Glass on macOS 26.

### Performance
- The canvas renders off the main thread into reused IOSurfaces: committing an annotation on a 4K capture no longer blocks the
  main thread for ~22 ms, drag frames redraw only the changed region, and long freehand strokes stay at a constant cost.
