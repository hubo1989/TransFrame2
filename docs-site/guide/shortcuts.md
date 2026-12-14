# Keyboard Shortcuts

Everything below works without leaving the frozen frame. Global shortcuts are configurable in **Settings › Shortcuts**;
the app rejects a shortcut that collides with another one.

## Global shortcuts

| Action | Default |
| --- | --- |
| Capture Region | `⇧⌘4` |
| Capture Full Screen (display under the pointer) | `⇧⌘3` |
| Capture and Translate | `⇧⌘T` |
| Translate Selected Text | `⇧⌘Y` |
| Translate and Insert | `⇧⌘I` |
| Polish and Replace Selection | `⇧⌘P` |
| Pick Color | `⌃⌘C` |

The last three act on the text selected in the frontmost app and need the **Accessibility** permission.

## Menu bar

| Action | Shortcut |
| --- | --- |
| Open Image… | `⌘O` |
| Translation History | `⇧⌘H` |
| Settings… | `⌘,` |
| Quit TransFrame 2 | `⌘Q` |

## Capture overlay

| Key | Action |
| --- | --- |
| `Tab` | Cycle overlapping windows under the pointer |
| `Space` | Toggle window snapping (free selection) |
| Arrow keys | Nudge the selection — `Shift` = 10 pt, `Option` resizes |
| `C` | Copy the HEX color under the pointer |
| `Enter` / `⌘C` | Copy the image and close (`⌘C` copies selected in-place text when there is one) |
| `⌘S` | Save |
| `P` | Pin the image |
| `T` | Translate (the **T** button in the toolbar) |
| `M` | Export Markdown in the background |
| `⌘Z` / `⇧⌘Z` | Undo / redo |
| `Esc` | Step back: clear the in-place selection, close the drawer, close the results, leave capture |

## Annotation tools

Letter keys pick tools; digits `1`–`9` follow the toolbar order. In the capture overlay `T`, `P`, `C` and `M` are
reserved for actions, so Text and Mosaic are reached with `8` and `7`.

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
| — | Object erase (retouch) | `E` |

While annotating: hold `⌘` for squares, circles and 45° lines; arrow keys nudge the selected annotation; `⌫` deletes it;
`⌘Z` / `⇧⌘Z` walk the 50-step undo history.

## In-place text on the image

| Action | How |
| --- | --- |
| Highlight a recognized line | Hover it |
| Select one or more lines | Click or drag across them; `A` selects every line |
| Copy the selected text | `⌘C`, or right-click › Copy Line / Copy All (plus Copy Translation / Copy Original after translating) |
| Translate it | Right-click › Translate |

## Pins

| Action | How |
| --- | --- |
| Zoom | Scroll (25–400 %) |
| Opacity | `⌥` + scroll |
| Edit the pinned image | `E` |

## Related

- [Capture & annotate](/guide/capture-annotate)
- [Translation & polish](/guide/translate-polish)
