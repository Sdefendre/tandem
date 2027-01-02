# Run live vision on a Mac

Live vision is an opt-in, read-only feature for macOS 15 or newer. It sends selected JPEGs of one inspected window to a local OpenAI-compatible vision model. You approve each image separately. The option is off by default.

In the menu-bar app, open Settings and turn on **Live local window vision**. It enables the in-app screenshot option, still requires macOS Screen Recording access, only accepts a loopback provider, and exposes frame rate, maximum edge, and change-threshold controls. Tandem can guide you to an observed control in this mode. It cannot click, type, launch apps, or otherwise change your Mac.

The stream signals when a frame is needed. Tandem takes a fresh window image between two Accessibility reads and masks sensitive or unreadable regions from both reads before encoding the JPEG. A standard secure text field is masked whole, because its pixels can be visible even though its text is never read. The stream queues only the time of the selected frame and the selection latency. Screen and Accessibility reads are not atomic. Rapid changes and text unavailable to Accessibility can still expose private content.

Tandem smooths the masked image by half a pixel to help the local model [read sharp text at native resolution](research/live-digits-2026-12-27.md). It then fills the masks with black again before encoding. The image keeps its original capture dimensions.

## Start a local model

For the Qwen3-VL pair below, place both files in `~/Models/tandem-vlm` or set `TANDEM_VLM_DIR` to their directory. Run `scripts/local-vision.sh` in a terminal and leave it open. Set the Tandem base URL to `http://127.0.0.1:18652/v1`, the model to `local-vlm`, and leave the key blank. Check the server with `curl -fsS http://127.0.0.1:18652/health`. The script starts a local service without downloading weights or changing app settings.

Use a server you trust. A loopback address can still point to a proxy that forwards requests elsewhere. Use a disposable window without private text, credentials, or notifications. Images can expose fields that Accessibility hides.

Download the model and matching projector from [ggml-org/Qwen2.5-VL-3B-Instruct-GGUF](https://huggingface.co/ggml-org/Qwen2.5-VL-3B-Instruct-GGUF/tree/main). In the directory with both files, start [llama-server with multimodal support](https://github.com/ggml-org/llama.cpp/blob/master/docs/multimodal.md).

```sh
llama-server --host 127.0.0.1 --port 18652 --alias local-vlm --offline --log-disable --jinja \
  -m Qwen2.5-VL-3B-Instruct-Q4_K_M.gguf \
  --mmproj mmproj-Qwen2.5-VL-3B-Instruct-Q8_0.gguf
```

For a smaller model, use [ggml-org/Qwen3-VL-2B-Instruct-GGUF](https://huggingface.co/ggml-org/Qwen3-VL-2B-Instruct-GGUF/tree/main). Replace both filenames with `Qwen3-VL-2B-Instruct-Q8_0.gguf` and `mmproj-Qwen3-VL-2B-Instruct-Q8_0.gguf`.

## Prepare the window

1. Unlock the Mac. In a second terminal, run `swift build` from the repository root.
2. Run `.build/debug/tandem --permissions`. Check that `AXIsProcessTrusted` and `CGPreflightScreenCaptureAccess` are both true. If needed, grant the terminal Accessibility and Screen Recording access in **System Settings → Privacy & Security**. Relaunch the terminal and check again.
3. Open a test window with a visible button. Keep its position and size stable. After starting either command below, bring that window to the front within three seconds.
4. Review the app and process in each prompt. Type a fresh `y` and press Return to approve. If you switch to Terminal to answer, Tandem tries to reactivate the reviewed app. Decline or press Control-C to stop.

## Benchmark the model

```sh
.build/debug/tandem vision-bench --base-url http://127.0.0.1:18652/v1 --model local-vlm --max-edges 448,768,1280 --frames 5
```

Approve one local Accessibility inspection. Its text stays on the Mac. Each of the 15 image transfers needs its own approval. Each sample starts a window stream at the requested size and takes its first selected frame. This works with static content that would otherwise produce idle callbacks. Keep the scene constant because each size uses a separate capture.

Each request asks "Name the frontmost app and one visible button." The benchmark requires a nonempty reply. It discards the answer without grading or printing it. A successful benchmark does not establish tool-calling support.

Standard output contains one JSON line per frame and one median per requested long edge. The timings exclude human review and stream setup.

| Field | Meaning |
| --- | --- |
| `capture_to_selected_ms` | Window server display timestamp through luma selection, including delivery delay |
| `fresh_capture_ms` | Both Accessibility reads and the fresh window capture between them |
| `encode_ms` | Masking, edge smoothing and JPEG encoding of the fresh capture |
| `jpeg_bytes`, `width`, `height` | Compressed byte count before base64 and actual image dimensions in pixels |
| `vlm_ms` | Request serialization through the HTTP response, including model processing |
| `prompt_tokens` | Server-reported prompt tokens, when available. The median uses only reported values. |

## Run the agent

The agent needs a model and chat template that support tool calls as well as images.

```sh
.build/debug/tandem --live-vision --base-url http://127.0.0.1:18652/v1 --model local-vlm \
  --live-fps 2 --live-max-edge 768 --tools get_ui_tree,screenshot,wait \
  'Call get_ui_tree first. Name one visible button in the approved window image, then finish.'
```

`--live-vision` enables vision for this run. In agent mode, approving `get_ui_tree` allows Tandem to send accessible text to the model. After successful inspection, Tandem captures images locally and asks before sending each one. If you restrict tools, include both `get_ui_tree` and `screenshot`. The other live tools are `list_apps`, `wait`, `highlight`, `annotate`, `clear_annotations`, and `done`.

| Option | Default | Range |
| --- | --- | --- |
| `--live-fps` | 2 | 1 to 10 frames per second |
| `--live-max-edge` | 768 | 64 to 4096 pixels. No upscaling. Dimensions round to even pixels. |
| `--live-threshold` | 8 | 1 to 255 luma levels of mean absolute difference per tile |
| `--live-quality` | 0.75 | 0 to 1 JPEG quality |

ScreenCaptureKit omits the cursor. Tandem compares a 64 × 64 luma grid in 8 × 8 tiles against the last selected frame. It selects the first complete frame and any frame where a tile meets the threshold. Minor changes may go undetected. Only the newest pending change triggers the next fresh capture for review.

A `screenshot` call uses a pending change to trigger a fresh capture. If there is no pending change, Tandem restarts capture on the same window so even a static scene can supply a new complete frame. Review the new image separately. If no complete frame arrives within five seconds, Tandem stops.

## Privacy and limits

- Tandem matches the inspected window by process and bounds. It uses titles only to break ties. A missing or ambiguous match stops the run. During capture, Tandem checks the focused Accessibility window, process, and bounds. There is no live display fallback. Standalone `--vision` retains its existing main-display screenshot behavior.
- Review identifies the app, provider, dimensions, and JPEG byte count. The bytes stay fixed during approval. There is no image preview.
- Only loopback endpoints are allowed. Tandem refuses redirects and attaches the approved JPEG to one request. Chat history records which turn showed an image. Tandem keeps live frames out of chat history, logs, and files. The server controls its own retention.
- Stop, cancellation, and errors end capture and discard pending frames. Stopping cannot recall an image already sent.
- Live mode adds no microphone, video recording, or input automation. The benchmark measures individual requests. It does not measure continuous throughput or task completion.

## Measured latency

TODO: Record results on an unlocked MacBook Pro with the model, projector, server version, hardware, window dimensions, and per-size medians.
