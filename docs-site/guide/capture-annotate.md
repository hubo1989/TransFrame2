# Capture & Annotate

Every capture starts the same way: the shortcut freezes **all** displays — video and menus stop with them — and a
selection overlay appears on the frozen pixels. You can select, annotate, redact, recognize and translate without ever
leaving that frame.

## Capture modes

| Mode | How to start |
| --- | --- |
| Region | `⌘⇧4` (default) |
| Full display under the pointer | `⌘⇧3` (default) |
| Capture, then translate | `⌘⇧T` (default) |
| Delayed capture — 3 / 5 / 10 s, cancellable | Menu bar › Delayed Capture |
| Scrolling capture | Menu bar › Scrolling Capture |
| Fixed aspect ratio — `1:1`, `4:3`, `16:9`, `9:16` | Menu bar › Capture by Aspect Ratio |
| Screen pixel ruler | Menu bar › Screen Ruler |
| Pick a color anywhere | `⌃⌘C` (default) |

Global shortcuts are configurable in **Settings › Shortcuts**; a shortcut that collides with another one is rejected.

Options in **Settings › General › Capture**:

- **Detect windows automatically** — highlights the topmost window under the pointer; click to select it, double-click to
  copy the screenshot to the clipboard. `Tab` cycles overlapping windows, `Space` switches to a free selection.
- **Hide desktop icons in captures** — Finder desktop icons stay out of the frame.

Clicking outside the selection or pressing `Esc` leaves capture.

## Working with the selection

- **Precise selection**: fixed ratio presets, an on-screen pixel ruler, arrow keys to nudge (`Shift` = 10 pt,
  `Option` resizes).
- **Quick actions** after selecting: `Enter` or `⌘C` copies and closes, `⌘S` saves, `P` pins the image, `T` translates,
  `M` exports Markdown, `C` copies the HEX color under the pointer, `Esc` steps back one level.
- **Quick Access bar** — a floating preview after capture that you can drag a PNG straight out of into another app.

## Annotate

Thirteen tools, usable directly on the frozen screen or later in the editor. Letter keys pick tools, digits `1`–`9`
follow the toolbar order, and holding `⌘` constrains squares, circles and 45° lines.

| # | Tool | Key |
| --- | --- | --- |
| 1 | Rectangle | `R` |
| 2 | Ellipse | `O` |
| 3 | Line | `L` |
| 4 | Arrow | `A` |
| 5 | Freehand | `D` |
| 6 | Highlight | `H` |
| 7 | Mosaic | `M` |
| 8 | Text | `T` |
| 9 | Numbered label | `N` |
| — | Privacy redaction | `X` |
| — | Callout | `B` |
| — | Spotlight | `G` |
| — | 2× magnifier | `U` |

::: tip In the capture overlay
`T`, `P`, `C` and `M` are reserved for actions (translate, pin, copy color, Markdown). The Text and Mosaic tools are still
one key away through their digits: `8` and `7`.
:::

- **Every button explains itself** — hover for its name, shortcut and a one-line how-to, also over the full-screen
  capture overlay and the results drawer.
- **Style bar** for the current tool or selection: palette, screen color picker, system colors, line width, text size,
  mosaic strength, fill and fill color. A new annotation stays selected so you can adjust it straight away; changing a
  style touches only that property, and one slider drag is one undo step.
- Move, resize and re-aim (callout pointers too), nudge with the arrow keys, delete with `⌫`, 50-step undo
  (`⌘Z` / `⇧⌘Z`).

## Retouch on the image

- **Object erase** (`E`) — removes an object with edge-pixel inpainting, built for solid and gentle gradient backgrounds.
- **Click-to-edit text** — click text on the image to rewrite it; the text is recognized on this Mac with Apple Vision.

Both are undoable and export cleanly.

## Smart mosaic

Smart mosaic scans the image on this Mac, lights up what it found, pixelates it in one undoable step and tells you how
many areas it covered — or that nothing private was found. Detection can optionally be improved with a cloud model
(**Settings › Privacy**).

## Beautify & stitch

- Frame images with rounded corners and soft shadows, on gradient or dot-grid backgrounds.
- Social canvas presets: `1080×1080`, `1080×1350`, `1080×1920`.
- Stitch several images horizontally, vertically or in a grid.

## Editor, pins and history

- Non-destructive crop; export PNG / JPEG / HEIC; upload to PicGo, Aliyun OSS, Tencent COS or Qiniu Kodo
  (**Settings › Image Hosting**).
- Pins float above other windows with scroll zoom (25–400 %), `⌥`-scroll opacity, click-through and keep-on-top. Press
  `E` on a pin to edit it.
- Searchable translation history with favorites, JSON / CSV / Markdown export and optional on-device semantic search;
  a separate color history stores what `⌃⌘C` picked, with HEX, RGB, SwiftUI and CSS OKLCH copy formats.

## Next

- [OCR & Markdown export](/guide/ocr-markdown)
- [Keyboard shortcuts](/guide/shortcuts)
