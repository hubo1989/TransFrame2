# OCR & Markdown Export

TransFrame 2 recognizes text on this Mac by default and adds native ONNX PaddleOCR for higher accuracy and structured
Markdown — without Python, pyenv or any external runtime setup.

## Recognition engines

| Engine | Where it runs | Notes |
| --- | --- | --- |
| **Apple Vision** (default) | On this Mac | Pre-runs silently once the selection settles, so clicking Recognize feels instant. |
| **Apple Document Recognition** (macOS 26) | On this Mac | Structured document recognition. |
| **PaddleOCR (Local)** — `PP-OCRv5_mobile` | On this Mac | In-process ONNX Runtime; downloaded on demand and verified by SHA-256. |
| **`PP-OCRv5_server`** | On this Mac | Used by background Markdown export for maximum accuracy. |
| **PaddleOCR cloud endpoint** | Remote | Optional. |
| **Vision models** — OpenAI Compatible, Claude, Gemini, Local model | Remote or local | Optional; content passes the privacy guard first. |

**Settings › Engines** has two pickers: **Recognize Text engine** (Apple Vision or PaddleOCR (Local)) and **Screenshot
translation analysis** (Apple Vision, Apple Document Recognition, PaddleOCR, OpenAI Compatible, Claude, Gemini, Local
model), plus endpoints, models and API keys for the remote ones.

## On-demand downloads: why the app is small

The app bundle ships without the ONNX Runtime and without the models. The first time you use a local Paddle engine, the
app downloads what it needs, verifies every file by SHA-256 and loads the runtime with `dlopen`:

| What | Where it lands |
| --- | --- |
| ONNX Runtime 1.31.0 (`libonnxruntime.dylib`, `arm64` or `x86_64`) | `~/Library/Application Support/TransFrame2/Runtime/onnxruntime-1.31.0/<arch>/` |
| PaddleOCR models (`PP-OCRv5_mobile` / `PP-OCRv5_server`) | `~/Library/Application Support/TransFrame2/Models/paddle-onnx/` |

That keeps the released disk image at about 11 MB instead of shipping several hundred megabytes of runtime and weights.

## Use your own model directory

**Settings › Engines › PaddleOCR** shows the live model status, the mode picker (**Fast** / **Accurate**), a
**Local model folder (accurate mode)** field and the cloud endpoint. Next to the folder field:

- **Browse…** — pick any folder on disk; the Paddle model status refreshes automatically after the change.
- **Reset to Default Directory** — appears once a custom folder is set and returns to the default directory above.

Files in a custom directory must use the expected names and pass the same SHA-256 verification as the downloaded ones.
If some files are present but do not verify, the app refuses them with a checksum error instead of silently
re-downloading.

The same page has a **Download Models** button when a model set is still missing, and a **Retry** button after a failed
download.

## Results: three ways to read them

- **1:1 side-by-side drawer** — the results panel matches your selection height and sits next to it (it flips or hugs
  the edge when space is tight). A sweeping scan light plays over the selection while recognition or translation runs,
  the footer shows how long recognition took, and results can be copied automatically
  (**Settings › General › Auto-Copy**, separately for recognition and translation).
- **In place on the image** — recognized lines are drawn on the original image. In **Settings › General › Translation on
  Images** choose *Automatic* (replaces tightly stacked lines such as terminals and code, shows spaced text below the
  original), *below the original* or *in place of the original*.
- **Live-Text-style selection** — hover a recognized line to highlight it, click or drag to select several (`A` selects
  them all) and `⌘C` to copy the text. Right-click for *Copy Line* / *Copy All* in recognition mode, plus *Copy
  Translation*, *Copy Original* and *Copy Line* once the lines are translated, and *Translate* to translate the
  selection.

Lines that are already in the target language are left alone: they are not sent to any engine and no duplicate
"translation" is drawn.

## Markdown export

Press `M` in the capture toolbar or the results drawer to convert the screenshot into structured Markdown **in the
background** — the overlay stays usable while it runs.

- **Local** — `PP-OCRv5_server` on ONNX Runtime plus a pure-Swift geometric reconstruction of multi-column reading order,
  headings, lists, code blocks and tables.
- **Cloud VLM** — a vision model of your choice (OpenAI-compatible, Claude, Gemini or a local model), with local privacy
  redaction applied before upload.

Pick the engine in **Settings › Engines › Markdown export**.

When the export finishes, a corner banner lets you copy the Markdown or save it as a `.md` file. The menu bar shows the
running export and can cancel it.

## AI extras (all optional)

Structure-preserving recognition (tables, formulas, code), smart actions (copy a table as Markdown/CSV, open a link, add
a calendar event), a glossary that remembers your corrections, tone rewriting and content-based file naming — on
supported systems using the on-device foundation model. Configure them in **Settings › AI** and **Settings › Glossary**.

## Next

- [Translation & polish](/guide/translate-polish)
- [Privacy & security](/guide/privacy)
