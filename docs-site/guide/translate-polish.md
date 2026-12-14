# Translation & Polish

TransFrame 2 translates what you capture and the text you select in other apps, with a configurable engine chain,
a side-by-side comparison mode and a one-keystroke polish that rewrites the selection in place.

## Engines

Apple Translation (macOS 26), MTranServer, OpenAI-compatible endpoints (several instances can be configured), Claude,
Gemini, Google, DeepL and Baidu. Credentials and endpoints live in **Settings › Engines**.

Two routing modes:

| Mode | What it does |
| --- | --- |
| **Fallback Chain** | Up to **5** engines in priority order; the next engine takes over when one fails. |
| **Compare** | **2–4** engines side by side, so you can switch between results without translating again. |

## Translate a screenshot

Press `⌘⇧T` to capture and translate in one step, or select an area and press `T` (the **T** button in the capture
toolbar).

- A scan light sweeps over the selection while it runs; the results drawer opens next to the selection at the same
  height and shows how long recognition took.
- Results can be copied automatically (**Settings › General › Auto-Copy › Auto-copy translation results**).
- Translations can be drawn on the image instead — **Settings › General › Translation on Images**: *Automatic*, below
  the original, or in place of the original.
- Lines that are already in the target language are never sent to an engine and never drawn twice.

Source and target languages are configured in **Settings › Languages**; prompts in **Settings › Prompts**; fixed terms
in **Settings › Glossary**.

## Text anywhere

These shortcuts work while another app is frontmost; they need the **Accessibility** permission.

| Action | Default shortcut | What happens |
| --- | --- | --- |
| **Translate Selected Text** | `⌘⇧Y` | Reads the selection in the frontmost app and shows the translation in a popup. |
| **Translate and Insert** | `⌘⇧I` | Translates the selection and writes the result back where it was — the target is verified first, and on failure it falls back to a paste with your clipboard restored. |
| **Polish and Replace Selection** | `⌘⇧P` | Rewrites the selected text in place with the AI engine from **Settings › AI › AI engine** — no translation, same language. |

- All three appear in the menu bar with their current shortcut, and all three are configurable in
  **Settings › Shortcuts** (conflicting shortcuts are rejected).
- **Polish** needs a configured AI generation engine — an on-device foundation model on supported systems, or one of the
  language model engines you set up. When none is available, the menu item stays disabled and explains why
  ("No AI engine is available. Configure a language model engine first.").
- The tone used by Translate and Insert and Polish comes from **Settings › AI › Default tone for Translate and Insert**.

## History

Every translation is stored locally and can be searched, favorited and exported as JSON, CSV or Markdown
(**menu bar › Translation History**, `⇧⌘H`). Optional on-device semantic search is available in **Settings › AI**.

## Next

- [Keyboard shortcuts](/guide/shortcuts)
- [Privacy & security](/guide/privacy)
