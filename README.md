# Tandem

Tandem is an open-source Mac app you can talk to or type into. A model picks actions and Tandem carries them out on your Mac. The top-center pill and short-lived element callouts take their visual cues from the Skydive concept video. The panel keeps a trail of actions, asks for approval before sensitive steps and has a Stop button.

## Run locally

Use macOS 14 or newer with Swift 6 and Swift Testing. From the repository root, build the Swift package and the ad-hoc signed menu bar app.

```sh
swift build
swift test
scripts/bundle-app.sh debug
open dist/Tandem.app
.build/debug/tandem --permissions
```

On the development Mac mini, a standalone Command Line Tools installation initially failed to locate `TestingMacros`. The following invocation passed all 14 tests. Plain `swift test` also passed on a subsequent build. Use this workaround if you see the same missing plugin error.

```sh
swift test --disable-xctest -j 2 -Xswiftc -load-plugin-library -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
```

### Local model

The default model for this walkthrough is Qwen3 1.7B, served locally with `llama-server`. The app does not bundle the model or start the server. With llama.cpp installed, download [Qwen3-1.7B-Q4_K_M.gguf](https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/blob/main/Qwen3-1.7B-Q4_K_M.gguf) into `.build/` after building. Removing that directory also removes the model.

```sh
shasum -a 256 .build/Qwen3-1.7B-Q4_K_M.gguf
```

The file tested here had SHA-256 `b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897`. Run this in its own terminal and leave it running.

```sh
llama-server --offline --log-disable --host 127.0.0.1 --port 18642 --model .build/Qwen3-1.7B-Q4_K_M.gguf --alias Qwen3-1.7B-Q4_K_M --jinja --reasoning off --parallel 1 --threads 3 --ctx-size 4096 --temp 0 --seed 42 -n 256
```

In Tandem Settings, set the base URL to `http://127.0.0.1:18642/v1` and the model to `Qwen3-1.7B-Q4_K_M`. Leave the key empty for this local server. You can also point Tandem at an OpenAI-compatible Chat Completions endpoint that supports function calling. The app saves each endpoint’s key in Keychain.

For a read-only CLI check, run the following in another terminal from the same repository root. This sends the list of running apps to the local model. The extra instructions helped the small model issue one tool call at a time.

```sh
curl -fsS http://127.0.0.1:18642/health
.build/debug/tandem --base-url http://127.0.0.1:18642/v1 --model Qwen3-1.7B-Q4_K_M --max-steps 5 --timeout 75 --tools list_apps --instructions 'Never call done in parallel. On your first turn call list_apps alone. After receiving a result, reply in plain English.' 'Check whether TextEdit and Safari are running. Report only those two statuses.'
```

Press **Control–Option–Space** to show or hide the panel. Type a goal or choose the microphone, then submit it. Inspect actions before approving them. Use **Stop** or press **Escape twice within one second** to cancel.

## Current limits

Real desktop demos need an unlocked Mac with the desktop visible. A person must grant Accessibility for control and Screen Recording for screenshots in System Settings. Microphone and Speech Recognition are separate grants. The app and terminal can have different permissions.

The development Mac was locked during the initial checks. TextEdit and Safari launched, but Tandem could not verify foreground focus or operate their controls. Screen capture failed. The local model sometimes returned multiple tool calls together, which Tandem rejected. Check the outcome yourself before relying on a model summary.

## Contributors welcome

Tandem was built in T3 Code on an M4 Mac mini. Codex gpt-6.3-astra led development and integration. Claude Opus 5.5 worked on the native interface, and Gemini 4 Neon implemented speech and Keychain storage. These development threads are separate from the model you run with Tandem.

Help improve the SwiftUI interface, add model integrations, build tool drivers or expand test coverage. See [Good first contributions](https://github.com/Sdefendre/tandem/issues/1) and [CONTRIBUTING.md](CONTRIBUTING.md).

[MIT license](LICENSE)
