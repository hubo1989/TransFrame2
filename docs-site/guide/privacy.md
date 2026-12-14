# Privacy & Security

TransFrame 2 is built so that the default path never leaves your Mac. There is no telemetry and no account.

## What stays on this Mac

- **Apple Vision OCR** and the **local ONNX PaddleOCR** models run on your machine.
- **History** — translation history and color history are stored locally, with a configurable retention limit
  (**Settings › General › History**).
- **Smart mosaic** detection runs locally; using a cloud model to improve it is an explicit opt-in
  (**Settings › Privacy › Use cloud models to improve smart mosaic detection**).
- **Your own redactions are always burned into exported images.**

## The privacy guard

Before anything is sent to a cloud engine, the app checks it for sensitive content **on this Mac** and masks what it
finds. The result tells you how many items were masked, and you can undo the masking and resend.

**Settings › Privacy** offers:

| Setting | Meaning |
| --- | --- |
| Check for sensitive content before cloud requests | Master switch for the guard. |
| Mask automatically | Which categories are masked: API keys and tokens, private keys, passwords, payment card numbers, ID numbers, phone numbers, email addresses. |
| Confidence threshold (%) | How sure the detector must be before it masks. |
| Also check requests to local-network engines | Extend the guard to engines on your LAN. |
| Send app name and window title to language models as context | Off by default; adds context for better translations. |
| Use cloud models to improve smart mosaic detection | Off by default. |

::: warning
Detection runs on this Mac. It lowers the risk but cannot catch everything — review what you send when it matters.
:::

## What does reach the network

Only what you ask for:

- **Cloud engines you configured** — translation, cloud VLM Markdown export, the PaddleOCR cloud endpoint, cloud
  smart-mosaic detection. Everything above passes the guard first.
- **Model downloads** — the first time you use a local Paddle engine, the app downloads what is missing and verifies
  every file by SHA-256:
  - the **ONNX Runtime** 1.31.0 archive from the GitHub releases of `csukuangfj/onnxruntime-libs`
    (`github.com/csukuangfj/onnxruntime-libs`), with `gh-proxy.com` as fallback;
  - the **PaddleOCR models** (`PP-OCRv5_mobile` / `PP-OCRv5_server`) from Hugging Face
    (`huggingface.co/PaddlePaddle/PP-OCRv5_*_onnx`), with `hf-mirror.com` as fallback.
  Only missing files are fetched — anything that already passes SHA-256 verification in the model folder is reused.
- **Update checks** — the signed Sparkle appcast published with each release.

## Permissions

| Permission | Used for |
| --- | --- |
| Screen Recording | Freezing and capturing the screen. |
| Accessibility | Reading and replacing selected text in other apps, and registering global shortcuts. |

Neither permission is used to collect data.

## Credentials and updates

- API keys are stored in the **macOS keychain** and unlocked per session — never in plain settings files.
- Release builds are signed with a Developer ID, use the Hardened Runtime, are notarized by Apple, and updates are
  verified with an EdDSA signature (Sparkle).

## Reporting a security issue

See [SECURITY.md](https://github.com/hubo1989/TransFrame2/blob/main/SECURITY.md).
