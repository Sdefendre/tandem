# MacBook Pro verification, December 14, 2026

This is a real run of the Tandem app (not the CLI) against a local model, recorded on a MacBook Pro (Apple M4 Pro, macOS 27.3, Apple Swift 6.4.2) on December 14, 2026 at about 7:23 PM Eastern. The repository was at commit 1b0657f.

## What ran

- Model: Qwen3-1.7B-Q4_K_M (SHA-256 b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897), served by llama.cpp on loopback with the [documented command](../../../README.md#local-model).
- App: `dist/Tandem.app` from `scripts/bundle-app.sh debug`, using the default endpoint `http://127.0.0.1:18642/v1` and model `Qwen3-1.7B-Q4_K_M`. No settings were changed and no key was used.
- Task typed into the panel: `Check whether TextEdit and Safari are running. Report only those two statuses.`
- The model called `list_apps`, the call succeeded and the model finished with: `TextEdit is not running. Safari is running.` I did not independently check those two statuses on this Mac.
- The panel appeared over a plain backdrop that was added only for the capture, so nothing from the desktop shows in the video or stills. The capture is cropped to the panel. The line "In T3 Code (Beta)" under the task is the app Tandem recorded as frontmost.
- The text was sent to the app by a script that posts key events to the Tandem process. No approval prompt appeared because `list_apps` is read-only.

## Files

| File | Shows |
| --- | --- |
| [tandem-demo.mp4](tandem-demo.mp4) | 24 second recording of the panel: idle, typing, Thinking, the action trail and Done |
| [1-idle.png](1-idle.png) | Idle pill |
| [2-typed.png](2-typed.png) | Task typed into the pill |
| [3-thinking.png](3-thinking.png) | Thinking with the task at the top of the trail and a Stop button |
| [4-done.png](4-done.png) | Done: trail with `list_apps`, `list_apps succeeded` and the finished report |

## CLI trail for the same model and tool

The app does not write JSONL. This is the trail from the README's CLI check on the same Mac, with the same model, run a few minutes earlier:

```
{"event":"call","time":"2026-12-15T00:13:52Z","tool":"list_apps"}
{"event":"result","status":"ok","time":"2026-12-15T00:13:52Z","tool":"list_apps"}
{"event":"call","time":"2026-12-15T00:13:52Z","tool":"done"}
{"event":"finished","time":"2026-12-15T00:13:52Z"}
```

## Limits

Accessibility was not granted to the app on this Mac, so no click, typing or UI-tree action was exercised. Only the read-only `list_apps` tool ran. One earlier attempt in the same session stopped with "Could not reach the model provider" because the local server had exited. It was restarted and the run above is the next attempt.
