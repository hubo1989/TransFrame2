# FAQ

## Do I need Python or pyenv?

No. Since 0.0.005 the local PaddleOCR engines run in-process on the ONNX Runtime. Nothing external is installed and no
Python environment is touched.

## Why is the download only about 11 MB?

The ONNX Runtime and the PaddleOCR models are not bundled. They are downloaded on demand the first time you use a local
Paddle engine and verified by SHA-256. See [OCR & Markdown export](/guide/ocr-markdown).

## "Check for Updates" says it cannot check right now — is my version current?

Since 0.0.006 the update feed may follow cross-origin HTTPS redirects (the appcast is served through GitHub's release
redirect) while sensitive headers are stripped on an origin change, which removes the false "temporarily unable to
check" message when you already run the latest build. If it still fails, check your network or proxy — the feed is
`https://github.com/hubo1989/TransFrame2/releases/latest/download/appcast.xml`.

## Is TransFrame 2 visible in Command+Tab and the Dock?

Yes — always, since 0.0.006. The menu-bar icon stays as well. Reopening the app when no window is visible opens
**Settings**.

## Can I run it next to TransFrame 1.x?

Yes. It is a separate app (`com.transframe.v2`) and does not import 1.x settings, keys or history.

## What is the difference between macOS 15 and macOS 26?

macOS 26 adds Apple Translation, structured document recognition and Apple Foundation Models. Everything else — capture,
annotation, Apple Vision OCR, local ONNX PaddleOCR, cloud engines, Markdown export — works on macOS 15.

## Where are the models stored, and can I use my own?

By default:

- Models: `~/Library/Application Support/TransFrame2/Models/paddle-onnx/`
- ONNX Runtime: `~/Library/Application Support/TransFrame2/Runtime/onnxruntime-1.31.0/<arch>/`

To use your own folder, pick it in **Settings › Engines › Paddle › Browse…**; **Reset** returns to the default. Files
must carry the expected names and pass the SHA-256 check.

## Does it work offline?

Apple Vision OCR and the local ONNX engines do. Cloud engines (and cloud VLM Markdown export) need network access, and
Apple Translation needs its language pair downloaded once.

## Some lines were not translated — why?

Lines that are already in the target language are skipped on purpose: they are not sent to any engine and no duplicate
"translation" is drawn over them.

## Why is "Polish and Replace Selection" greyed out?

Polishing needs an AI generation engine — the on-device foundation model on supported systems, or a language model you
configured in **Settings › AI › AI engine**. Without one, the menu item stays disabled and says so.

## Does TransFrame 2 collect anything?

No telemetry and no account. Content only leaves the Mac when you use a cloud engine, and it passes the local privacy
guard first — see [Privacy & security](/guide/privacy).

## Which languages does the interface support?

English, 简体中文, Deutsch, Español, Français, Italiano, 日本語, 한국어, Português and Русский
(**Settings › General › Interface › Language**).

## How do I report a bug or contribute?

Open an issue on [GitHub](https://github.com/hubo1989/TransFrame2/issues), and read
[CONTRIBUTING.md](https://github.com/hubo1989/TransFrame2/blob/main/CONTRIBUTING.md) before sending a pull request.
