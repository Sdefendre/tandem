# Tandem

Tandem is an open-source Mac app you can talk to or type into. A model picks actions and Tandem carries them out on your Mac. The top-center pill and short-lived element callouts take their visual cues from the Skydive concept video. The panel keeps a trail of actions, asks for approval before sensitive steps and has a Stop button.

## A real local run

![Tandem checking running applications with Qwen](docs/evidence/2026-12-14-mac-mini/during.png)
![Tandem reporting that TextEdit and Safari were running](docs/evidence/2026-12-14-mac-mini/trail.png)

These are AppKit exports of Tandem's own windows during a real run on a locked Mac. Desktop capture failed. See the [verification record](docs/evidence/2026-12-14-mac-mini/README.md) for the CLI action trails, failed focus checks, [permissions window](docs/evidence/2026-12-14-mac-mini/permissions.png) and cleanup.

A second run, in the app on a MacBook Pro with the screen unlocked, has a [24 second recording and stills](docs/evidence/2026-12-14-macbook-pro/README.md). The app showed the typed task, the `list_apps` call and the finished report.

## Run locally

Use macOS 15 or newer with Swift 6.2.3 or newer and Swift Testing. From the repository root, build the Swift package and the ad-hoc signed menu bar app.

```sh
swift build
swift test
scripts/bundle-app.sh debug
open dist/Tandem.app
```

For an app preview in a fresh worktree, run `TANDEM_OUTPUT_DIR="$PWD/dist/preview" scripts/bundle-app.sh debug --app-only`. This builds the app and its script helper without compiling the CLI and MCP targets. SwiftPM still resolves the package dependencies. For a release preview, use `release --app-only`. Once all products are built, the default can use less CPU because it plans just once. Keep the full checks above for contributions and CLI work. See the [debug measurements](docs/research/app-only-2026-12-25.md).

Immediately after a successful debug build in the same checkout, use `TANDEM_OUTPUT_DIR="$PWD/dist/preview" scripts/bundle-app.sh debug --skip-build` to package the existing binaries. This shortcut checks for missing products and newer inputs. It cannot detect every change, including restored timestamps, different flags or a new toolchain. Rebuild normally after any change.

[macOS CI](.github/workflows/ci.yml) builds the Swift package, runs its tests, and bundles the debug app on pull requests and pushes to `main`.

On the development Mac mini, a standalone Command Line Tools installation initially failed to locate `TestingMacros`. The following invocation passed on that Mac. Plain `swift test` also passed on a subsequent build. Use this workaround if you see the same missing plugin error.

```sh
swift test --disable-xctest -j 2 -Xswiftc -load-plugin-library -Xswiftc "$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
```

### Local model

The default model is Qwen3 1.7B, served locally with `llama-server`. The app does not bundle the model or start the server. With llama.cpp installed, download [Qwen3-1.7B-Q4_K_M.gguf](https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/blob/main/Qwen3-1.7B-Q4_K_M.gguf) into `.build/` after building. Removing that directory also removes the model.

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

To compare latency, run the same command twice. Add `--timings` before the goal for the default streaming run and `--no-stream --timings` for the buffered run. The last JSON line has `event` set to `timings`.

- `first_tool_dispatch_ms` measures the time from starting the first provider request until the first validated tool call goes to policy review. It includes any fallback request and excludes approval and execution.
- `streamed` tells you whether that call came from a stream. Both fields are `null` if no tool call reached dispatch.
- `total_wall_ms` covers the whole agent run, including approval and execution.

Press **Control–Option–Space** to show or hide the panel. During a run, the same shortcut starts a spoken correction instead. Type a goal and press Return, or use the microphone and pause. Review sensitive actions before approving them. Use **Stop** or press **Escape twice within one second** to cancel a run.

To try speculative decoding in `llama-server`, see the [experimental LFM3-1.7B and DFlash2 setup](docs/experimental/lfm3-dflash2.md).

#### Locals (optional)

On a Mac with Apple silicon, install [Locals](https://github.com/Generated-Computers/Locals) and start one of these models.

- `locals start --model lfm3` runs LFM3-1.7B, the small option (about 1 GB).
- `locals start --model muse-glimmer` runs Muse Glimmer 1.5, a dense 30B model for Macs with at least 24 GB of memory. Its build takes 14.8 GB of disk space and currently requires installing Locals from GitHub.

In **Settings → Provider → Locals preset**, choose the model you started, then click **Save**. Locals serves one model at a time. To follow whichever model is running, enter `locals` in **Model** before saving.

### Using the panel

To change the panel shortcut, choose **Settings → Shortcut → Record**. If macOS rejects a combination, Settings shows which shortcut remains active. If Tandem cannot install its shortcut handler, use the menu bar to show the panel and try **Reset** or restart Tandem.

Open Tandem again to show the panel. Choose **Guide** to inspect the front window and point to controls without changing them. **Act** enables the task tools and their approval prompts. Press **Command–D** or click the microphone, say “Can you open my calendar?” and pause. With **Run After Speaking** enabled by default, Tandem waits for about 400 ms of quiet on device. A trailing word like “and” or an unfinished clause can extend the wait to 700 ms. Server recognition always waits 700 ms. Each microphone activation uses one speech recognition request. Automatic runs and spoken corrections wait for Apple’s final transcript. Normal approval prompts still apply.

With **Run After Speaking** on, Tandem can start planning after 250 ms of unchanged dictation. It waits through incomplete phrases ending in words like “and” or “the”. Only a keyless loopback provider receives the partial request. This can include a typed prefix and recent conversation context. Planning uses the same nearby spelling as submission. A change of wording cancels the prediction. A final period, question mark, exclamation point or surrounding whitespace can still match if the rest of the request is unchanged. Tools, focus changes and reviews wait for submission. Draft-only dictation, spoken corrections and live vision skip this early request.

A pause after a complete phrase can end your turn. To give yourself more time, run `defaults write com.sdefendre.Tandem SpeechSilenceMilliseconds -int 700` and restart Tandem. On-device waits are clamped to 350–700 ms. Missing or invalid settings use 400 ms. To restore the default, run `defaults delete com.sdefendre.Tandem SpeechSilenceMilliseconds` and restart.

Turn on **Speak replies** in **Settings → Agent** to hear final replies and run status messages in the macOS voice. It’s off by default. Starting dictation to speak a new request or correction, submitting a prompt, or stopping a run immediately silences playback. Tandem doesn’t listen in the background for interruptions.

Click the keyboard or press Command–D while listening to edit before running. Stop, Escape and minimizing cancel automatic submission. Saying “cancel” or “never mind” as the whole utterance discards that utterance. Turn off **Run After Speaking** in the menu bar to dictate drafts. The arrow sends the words currently displayed.

Ask Tandem to circle, point to or label controls in Guide, Act, live vision or the CLI. The marks stay at fixed screen positions until cleared, replaced or the run ends. Stop clears them immediately. Clicks pass through the marks. In the menu-bar app, clicking another app still stops the run.

During a run, choose **Revise** to cancel and return the original request to the field. Check for changes already made before submitting the revision. The X minimizes the panel. Stop or two presses of Escape cancel a running task. Typing, clicking or scrolling in another app during execution also stops the run. Moving the pointer away from its planned position interrupts pointer motion.

To redirect a running task, type a correction below the Stop button and press Return or **Send**. Sending stops any correction still being dictated and discards its unfinished speech. When a picker is open, type or say a number such as “2 please” to select that item. Foreground typing and shortcuts temporarily return keyboard focus to the target app. If the run ends while you are typing, the panel keeps your unsent text separate from the revised request or spoken follow-up. **Edit as task** moves it into an empty task field for review. **New task** clears both drafts.

For a spoken correction, click the microphone beside **Revise** or press the panel shortcut and say, for example, “use the March report instead.” The correction ends on a pause even when **Run After Speaking** is off, and the arrow sends it right away. The panel shows it as **Correction queued**. Click its **x** to discard it before the run reaches it. Before the next model request, Tandem adds it to the running task as a user correction, and the trail shows **Correction applied** once that request succeeds. Several corrections apply in arrival order. A correction dismisses an obsolete approval or target picker and asks the planner to revise the proposal. You can still answer a target picker with a number or say “cancel.” When a launcher review is interrupted, only the updated request goes to the planner. Saved routine details and clipboard entries stay local. Wait steps can finish. A correction cannot undo an action already sent to the Mac. A correction that asks for a change, such as “create a note instead,” needs a successful action after it before the run can report success. Follow-ups see the corrections a finished run applied. Spoken corrections use on-device speech recognition only. If this Mac can’t recognize speech on-device, or Microphone or Speech Recognition access is missing, the panel shows a notice and records nothing. It never opens the Permissions window during a run. If recognition fails or times out, what was heard becomes a follow-up draft, never part of the run. Approval prompts still apply to any action that follows. The crossed-out microphone or one Escape press discards a correction still being spoken. Saying only “cancel” or “never mind” discards it too. Stop, two Escape presses, taking control (including moving the pointer while Tandem moves it) and **Revise** cancel the run and discard queued corrections. If a task fails or you decline a review while speaking a correction, Tandem stops the microphone and saves the words already heard as an editable follow-up. If the run finishes before the next step, an unapplied correction returns to the field as a follow-up draft. It never starts a run until you submit it.

A follow-up includes recent completed requests and answers for the current endpoint, model and tool profile, up to eight turns and 2,500 characters. If the latest answer alone exceeds that, Tandem shortens it. **New task** clears the in-memory history across providers. The panel menu shows the current model and host. [Live local window vision](docs/live-vision.md) requires a vision-capable local model and explicit approval for each selected frame.

During on-device Apple Speech dictation, Tandem preloads the front window's Accessibility data and pins spoken pointer references on the first matching partial, then revalidates the target inside that original app before sending reviewed, redacted text to the planner. Drafts discard speculative reads and require the original phrase and a current hit on submit; abandoned reads and cursor samples are discarded.

In Act mode, Tandem tries local commands before looking up a provider key. These include shortcuts such as “copy”, scrolling and pressing a uniquely matched control. The usual approval prompts still apply. Simple launch requests such as “Open Calendar” use a local list of known applications. Tandem checks which app came to the foreground before reporting success. Guide mode does not allow this action.

For pane-specific scrolling, the planner or an MCP client can inspect the window with `get_ui_tree` and pass an `AXScrollArea` ID to `scroll`, for example `{"id":"e3","direction":"down","amount":7}`. The amount is 1–50 lines. Tandem checks the pane under the pointer before posting the wheel event. A missing, changed or covered target fails without falling back to another pane. Omit `id` for ordinary front-window scrolling. For a targeted scroll, Tandem checks alternative points in the visible part of the pane when a nested scroller covers its center. Before using `click_at`, inspect with `get_ui_tree` and repeat the inspection after any action that can move content, including scrolling. A coordinate click must stay in the approved window and pane as the pointer moves.

### Launcher, routines and clipboard

In the Mac app, switch to **Act** and press **Command–K** in the task panel, click the grid icon or say “Show launcher.” The menu bar also has **Show Launcher**. Press Escape to return to your task. The launcher runs locally in Swift and takes inspiration from [Bloodcast](https://github.com/ChloeVPin/Bloodcast).

- **Find apps.** Type part of a name or initials like `vsc`, move with ↑ and ↓ and press Return. Star an app to favor it. Exact names win, then favorites and match quality, then successful launch counts. Use **Manage → Reset ranking** to clear the counts. Refresh scans the system and user Applications folders, running apps and apps you picked under **Manage → Add app**.
- **Use your voice.** In the regular task field, say “Open Calculator” or “Open cal.” A unique exact match launches directly. When a partial name matches or multiple copies have the same name, pick a result or click the mic and say its number. Tandem checks the selected app came to the front. Requests outside the local commands can still go to your configured provider.
- **Start a routine.** Choose **Manage → New routine**, name it `Coding`, then add Codex, Terminal and a project folder. Arrange the steps with the arrows and save. Say “Start coding” or “Run routine coding.” Review the full list before approving. Up to 12 steps can open apps or show folders in Finder, subject to the configured step limit. Stop skips the remaining steps. Completed steps stay in effect.
- **Recall copied text.** Under **Manage**, turn on **Remember copied text**. Focus an editable field in another app, bring up Tandem and say “Paste the second-to-last thing I copied” or “Paste clip two.” You can also say “Show clipboard history” or use the **Clipboard** tab. Review the text before it replaces the selection. This uses Accessibility and requires a field that supports replacing selected text. Switching fields during review cancels insertion. The system clipboard stays unchanged.
- **Get a quick answer.** Try “What is 18 plus 4?”, `12 * 8` or “Convert 5 miles to km.” Two-number arithmetic and common length, weight and temperature conversions work without a model. “Open Downloads,” “Open Documents,” “Open Desktop” and “Open Home” open standard Finder folders.

Clipboard history is off by default. When enabled, it samples new copies about every 400 ms and keeps up to 20 distinct plain-text entries of up to 8 KiB each in memory. Rapid copies may be missed. Tandem skips clips marked concealed or transient and recognized secrets. Unmarked passwords and other private text may still be captured. **Clear**, turning history off or quitting removes the history. Clipboard recall does not send entries to the planner, add them to conversation history or read their text aloud. Text inserted into another app can be visible in later window inspections. Favorites, app usage counts, added app paths and routines persist in local preferences. The CLI and MCP server cannot query this history or launch saved routines.

See the [launcher verification notes](docs/research/launcher-2026-12-25.md) for desktop checks and permission coverage.

### Voice Arrows

Focus the window you want to control. In Act mode, choose **Start Voice Arrows** from the Tandem menu bar icon or the panel’s Act menu. Say “left” or “right and left,” then pause. Wait for the arrows in the pill before speaking again. Tandem restarts Apple Speech after each final transcript. It targets about 350 ms of quiet before asking for the final result. Recognition and microphone restart take additional time.

Each phrase can contain up to eight directions (`left`, `right`, `up`, `down`), optionally joined by `and` or `then`. Other phrases are ignored. Voice Arrows sends keys directly without a model call or a per-key prompt, even when **Run After Speaking** is off. The pill shows the target app and the active state. Say “stop” or “cancel,” press Escape, click Stop, switch windows, or use your keyboard or mouse to stop. Guide mode and live vision disable Voice Arrows.

**Optional Gemini Decision 2 routing.** Start the app or CLI with a nonempty `GEMINI_API_KEY` in its process environment to enable it. Unset the variable and restart to disable it. When local matching misses, Tandem may send Google the current request text once, even with a local planner. If both shortcuts and scrolling are disabled, this step requires a matching launch or press phrase for an enabled tool. Tandem masks recognized secrets and excludes conversation history, window contents, Accessibility data and screenshots. A match needs at least 80% confidence and passes the usual local checks and approvals. A miss, error or one-second timeout falls back to your configured planner. Live vision skips this step.

### Troubleshooting voice input

| Symptom | What to check |
| --- | --- |
| The microphone opens setup | Allow **Microphone** and **Speech Recognition** for the running copy of Tandem. |
| The transcript stays in the field | Check **Run After Speaking** in the menu bar. If Apple Speech takes more than three seconds to finalize after the silence detector ends audio, Tandem keeps the draft for review. Read it before pressing the arrow. |
| The next request includes an earlier draft | Dictation appends to the text already in the field. Clear it before starting an unrelated request. |
| Tandem explains how to open an app | Choose **Act** and turn off **Live local window vision**. Both Guide and live vision restrict runs to read-only tools. |
| A follow-up goes unheard | Start the microphone again for each request or correction. |

### Local end-to-end checks

The [desktop verification record](docs/research/desktop-check-2026-12-16.md) covers the voice and vision tests, the measurements they report and the remaining live checks.

Run `TANDEM_VOICE_E2E=1 swift test --filter VoiceTests` on an unlocked desktop to inject a partial and final transcription and verify only the requested Calculator app opens. This exercises actual macOS app activation without microphone input. For a physical microphone test, say “Open Calculator” in Act mode, pause without pressing Return, and check that Calculator comes forward and the trail contains one launch. Repeat with Command–D during speech and check that the draft stays editable.

On an unlocked Mac, run `TANDEM_HIGHLIGHT_E2E=1 swift test` to check the temporary marker and persistent overlay windows, including Stop, completion and MCP clearing. These tests briefly display marks without clicking or capturing the desktop.

With the local Qwen server running on port 18642, use `TANDEM_LOCAL_E2E=1 swift test` or set that variable on the TestingMacros workaround above. These optional tests show the real panel, send a running-app list to the local provider, check a follow-up, stop a run and create a uniquely marked temporary file. Finder may open. The test removes only its matching disposable file. Normal tests do not require a model server.

## Permissions

The build script stages and verifies the app before installing it. A changed ad-hoc build can invalidate macOS grants even if System Settings still shows the old switches enabled. Use `TANDEM_OUTPUT_DIR="$PWD/dist/preview" scripts/bundle-app.sh release` to try a separate build. To replace an existing ad-hoc build and keep a backup, set `TANDEM_REPLACE_ADHOC=1`. For ongoing development, set `TANDEM_SIGN_IDENTITY` to a valid code signing identity from your Keychain and use it consistently. Switching signing identities can require fresh approvals.

Choose **Permissions…** from the menu bar to check the running copy. **Open Task Panel** lets you type commands such as “Open Calculator” or “18 times 4” without granting any access. You can also launch with `--show-panel` to go straight to the panel. Features that need a grant still check for it.

### If access is missing

1. Use **Request Access** for the feature you want. Only you can approve the macOS prompt. For Accessibility and Screen Recording, **No access** means this process cannot use that feature. macOS may have already asked. If the request leaves access unchanged, Tandem offers **Open Settings…** for the rest of this session.
2. Use **Open Settings…** to check the relevant category in **Privacy & Security**. For screen access, use the screen recording list. The system audio only list cannot grant screen access. A denied microphone or speech request also needs a change in Settings. A restriction imposed by macOS may require an administrator.
3. If a switch is already on, quit and reopen the exact app shown at the bottom of the window. **Show in Finder** locates it. After a rebuild, if an old Accessibility or Screen Recording entry is still enabled, remove only that stale entry and add the copy you located.
4. Verify **Allowed** in Tandem’s Permissions window. The terminal command `.build/debug/tandem --permissions` reports the CLI’s access separately.

### What each permission enables

| Permission | What it enables |
| --- | --- |
| Accessibility | Inspect and operate controls, post keyboard and pointer events, observe global Escape presses |
| Screen Recording | Capture the inspected app’s windows on the main display. Live vision samples one inspected window locally before review. Each image requires approval before transfer |
| Microphone and Speech Recognition | Transcribe dictation, spoken corrections and Voice Arrows with Apple Speech. Audio may go to Apple when on-device recognition is unavailable |
| Automation | macOS may prompt separately for AppleScript control of another app |

Use the onboarding window to check and request access, or go to **System Settings → Privacy & Security**. Grant access only to the app or terminal you intend to use. The CLI and app can have different grants.

## CLI and providers

Run `.build/debug/tandem --list-tools` to print all planner tools and their required arguments without contacting a provider. Each line is a signature such as `list_apps()` or `set_value(id, value)`. The list includes the vision-only `screenshot` and the agent-only `done`. Listing a tool does not enable it.

For a hosted provider, pass the name of an already-set variable with `--key-env`, for example `--key-env OPENAI_API_KEY`. Set the provider using `--base-url` and `--model`. Never put a key in the goal, base URL, instructions or command arguments.

Tandem requests streaming by default. Disable **Stream model responses** in Settings or pass `--no-stream` in the CLI to wait for complete JSON responses. Tandem retries without streaming if the provider initially rejects the request format or explicitly reports a streaming error. Unrelated errors such as context limits stop the run. If it returns ordinary JSON, Tandem uses that response directly. Both cases switch the rest of the run to buffered requests. A broken stream stops the run without a retry. Tandem limits buffered replies to 4 MiB and assistant text to 1 MiB of UTF-8 per reply.

Standard output is a JSON Lines trail without free-form arguments, raw UI text, model responses or images. It can include standard folder names, known foreground app IDs and, for UI actions, the number and kinds of window changes. A terminal shows the final report on standard error. A result of `denied`, `cancelled` or `skipped` means the action did not run. An `interrupted` result means execution started and its effect may be unknown. Check the target before retrying.

Interactive approvals require a terminal and a fresh `y` after each prompt. Redirected input cannot approve an action. There is no blanket approval flag. If you switch to Terminal to answer, the CLI tries to bring the reviewed app back to the front for actions that depend on it. If the target check fails, the run stops. This focus handoff still needs verification on an unlocked desktop.

After an approved inspection, the CLI shows a brief orange ring on the control selected by `highlight`. The ring does not click or take focus.

When depth, node or child limits leave controls out of an inspection, `get_ui_tree` puts `[UI tree truncated]` before the element list. A missing control may still be present in the window.

Press Control-C to cancel. `--tools` restricts the advertised and executable tools to a comma-separated list plus `done`. An unknown or empty name is an error. Add `--vision` only for a model with image input. Exit status zero means the model called `done` or returned a completed text report after a tool result. Either can describe a blocker. Check the actual outcome.

### Endpoint examples

For HTTP 401, check that the API key in Settings or the CLI environment variable belongs to the selected endpoint. For HTTP 429, wait before retrying and check the provider's rate limits and quota. Tandem stops on both errors and leaves provider response bodies and credentials out of the message.

Tandem appends `/chat/completions` to the base URL. Select a model that supports tool choice. For streaming, Tandem enables `parallel_tool_calls` so the model can return several calls. Tandem always runs them one at a time. Live vision and buffered requests disable that option. These are configuration examples. Provider support depends on the model and server implementation.

| Provider | Base URL | CLI key variable example |
| --- | --- | --- |
| [OpenAI](https://platform.openai.com/docs/api-reference/chat/create) | `https://api.openai.com/v1` | `OPENAI_API_KEY` |
| [xAI](https://docs.x.ai/docs/overview) | `https://api.x.ai/v1` | `XAI_API_KEY` |
| [Gemini](https://ai.google.dev/gemini-api/docs/openai) | `https://generativelanguage.googleapis.com/v1beta/openai` | `GEMINI_API_KEY` |
| [DeepSeek](https://api-docs.deepseek.com/) | `https://api.deepseek.com` | `DEEPSEEK_API_KEY` |
| [OpenRouter](https://openrouter.ai/docs/quickstart) | `https://openrouter.ai/api/v1` | `OPENROUTER_API_KEY` |
| [Ollama](https://docs.ollama.com/api/openai-compatibility) | `http://localhost:11434/v1` | Usually omitted locally |
| [LM Studio](https://lmstudio.ai/docs/developer/openai-compat) | `http://localhost:1234/v1` | Omit if authentication is disabled |

For `api.deepseek.com` and `deepseek/` models on `openrouter.ai`, the planner asks the provider to skip thinking before each tool call, including after failures and user corrections. [DeepSeek's thinking mode](https://api-docs.deepseek.com/guides/thinking_mode/) requires replaying reasoning with tool history, and Tandem discards that content. If an HTTP 400 names thinking or reasoning, Tandem retries once without the switch and leaves it out for the rest of the run. Local servers, OpenAI and other providers keep their existing defaults.

## MCP stdio server

On macOS 15 or newer, run `swift build` and point your MCP client at the absolute path to `.build/debug/tandem`. The client starts `tandem mcp` directly. No local model or API key is required. Keep `TandemScript` beside the binary if you enable AppleScript.

For [Claude Code](https://code.claude.com/docs/en/mcp) (`.mcp.json`) or [Cursor](https://cursor.com/docs/context/mcp) (`.cursor/mcp.json`), start with a small tool list.

```json
{
  "mcpServers": {
    "tandem": {
      "command": "/absolute/path/to/tandem/.build/debug/tandem",
      "args": ["mcp", "--tools", "list_apps,get_ui_tree,highlight,wait"]
    }
  }
}
```

For [Codex](https://developers.openai.com/codex/mcp/), add the same command to `~/.codex/config.toml`.

```toml
[mcp_servers.tandem]
command = "/absolute/path/to/tandem/.build/debug/tandem"
args = ["mcp", "--tools", "list_apps,get_ui_tree,highlight,wait"]
```

- `--tools NAME,NAME` restricts both `tools/list` and `tools/call`. Omitting it enables all 17 default tools, including `run_applescript`. The agent-only `done` tool is always excluded. An unknown or empty name stops the server at startup. Call one tool at a time.
- Include `get_ui_tree` in `--tools` if you request `press`, `set_value`, `click_at`, `highlight` or `screenshot`. The server rejects a list missing this dependency at startup. For screenshots, use `--vision --tools get_ui_tree,screenshot` and inspect the current window first. The [macOS permissions](#permissions) apply to the process running the server.
- Only `list_apps`, `highlight`, `annotate`, `clear_annotations` and `wait` run without review. Each change, UI tree and screenshot needs approval in a native dialog on the Mac. Deny is the default. stdin and stdout carry only JSON-RPC. Logs go to stderr.
- `SecretRedactor` masks recognized secrets in results and errors and blacks out matching Accessibility regions before JPEG encoding. The client receives approved content and may forward it to a model. [Review the limits](#safety) before sharing a screen. There is no OCR.
- Closing stdin, SIGINT or SIGTERM cancels pending review and active work. Tandem waits up to two seconds for tool cleanup, including stopping its AppleScript helper. Cancellation cannot undo actions or stop other processes already launched by a script.

### Teaching marks

Use `annotate` with up to 12 marks total. The following example uses IDs from the latest approved `get_ui_tree` inspection. Omit `replace` to add to the current set. A rejected batch leaves all previous marks intact. Call `clear_annotations` with `{}` to remove them. In MCP the marks last at most until the client session ends.

```json
{"marks":[{"kind":"circle","id":"e3"},{"kind":"arrow","id":"e4"},{"kind":"label","id":"e5","text":"Choose PNG","text_color":"#fea","background_color":"#17458B"}],"replace":true}
```

For known coordinates, replace `id` with `x` and `y` in global screen points, measured right and down from the primary display’s top left. Coordinates can be negative. A circle also needs `width` and `height` from 1 to 8,192 points. An arrow starts at `from_x`, `from_y` and ends at its target. The start is optional for an element ID. Labels require a single line of up to 64 characters. Text is optional on rings and arrows. Any caption accepts optional `text_color` and `background_color` in `#RGB` or `#RRGGBB` format. Omit either to keep its default. Coordinate-only calls work without Accessibility inspection.

## Architecture

```text
SwiftUI menu / panel + Apple Speech     CLI + JSONL
                   \                   /
                    TandemCore agent loop
                       ↕           ↓
               Chat Completions   Policy → review if needed
                                   ↓
              NSWorkspace · Accessibility · CGEvent
              ScreenCaptureKit · NSAppleScript helper
```

A model reply can contain several independent actions. Tandem assembles interleaved argument fragments by index and runs calls in order. A complete, validated call goes to review once the next index starts. The last call needs a successful finish or a complete final message. Tandem closes the stream without waiting for `[DONE]`. A dropped connection alone cannot authorize an action. A final JSON response uses the same ordered loop. Each call counts toward the step limit.

The panel shows assistant text as it arrives. Approval holds all later calls. Stop or a declined review ends the run. A correction, a failed tool result or a different target chosen in the picker discards the remaining proposals before asking the model to plan again. A new Accessibility tree can reassign IDs, so actions that rely on earlier targets need a new plan after an inspection or desktop change. An image also requires a new model request. The trail marks known, unexecuted calls as skipped. Tandem rejects recognized secret-bearing arguments before displaying a proposal. Only a `done` sent after seeing the results can end the run. If a reply puts `done` after its actions, Tandem runs the actions, ignores that early report and asks again. A reply with `done` before another call is rejected. A plain final reply after a tool observation can only end the run.

A pruned Accessibility tree gives controls short IDs. The executor invalidates references after changes and checks the target again before using it. After each UI action it waits for UI changes, compares the approved app's window from before and after the action, and reports what changed or "No change detected." A repeat guard tracks window state—including caret and selection movement—and stops dispatching repeated actions after two unchanged results. Approval covers the front window as well as the app: if another window comes forward while you decide, the run stops. Both reads stay on the app and window the step was approved for, and a window that appears after the action is reported without being read. The front app and window are checked again right before input is sent. Look-alike controls without a title or AXIdentifier are reported as counts rather than guessed one by one. If a read leaves elements out (node budget, depth, more than 80 children, or a failed read), the report is marked partial, claims no removals, and doesn't pair look-alike controls across the cutoff. Quoted values are cut to their first 39 characters, never from the middle. Structured actions take priority. Coordinate clicks and screenshots are fallbacks. Direct tools can show a standard Finder folder, open a reviewed HTTPS address in Safari, or create a new temporary UTF-8 note and reveal it in Finder. General file edits require an approved script or interaction with an editor.

## Safety

- The app stores planner keys in the macOS Keychain by validated base URL. A rebuilt ad-hoc app may need renewed access. Other settings use local preferences. The CLI reads the planner key from the variable named by `--key-env`. Both the app and CLI use `GEMINI_API_KEY` for optional Decision 2 routing. Use HTTPS except for a trusted loopback server.
- The selected provider receives your goal, instructions and tool results. These can include app names, window text, document contents, script output and approved screenshots. Standard secure AX text fields are skipped, but other sensitive content may be visible. Close private windows first.
- Before each request, Tandem masks common API keys (`sk-`, `xai-`, `ghp_`, `github_pat_`, `AKIA`, `AIza`, `xox…-`, `xapp-` and similar), JWTs, PEM and PGP private keys, US Social Security numbers and Luhn-valid cards in common groupings. This includes text in decoded tool arguments, even if it looks like an image attachment. Tandem refuses model names that match a secret pattern.
- Tandem checks Accessibility titles and values separately and looks for secrets split across sibling fields. Private-key blocks can span lines in the same window. A split inside a card group, a split across unrelated controls or a continuation after an already valid token can go undetected. Joining fields can also mask ordinary text.
- Screenshots are limited to the inspected app on the main display. Tandem excludes listed windows on other layers, checks the focused window as well as the app's window list, and blacks out fields with recognized secrets. Standard secure text fields are blacked out whole, since their pixels can be visible even though their text is never read. A failed Accessibility read or traversal limit (1,000 elements or depth 20 per window) blacks out the affected subtree. Tandem refuses capture if the window list is unavailable or a required frame is unknown. A change of foreground app discards the capture.
- **Check the screen before you approve.** There is no OCR. Images, custom drawing, normal-layer windows missing from Accessibility and content that changes during capture can expose secrets. Passwords, unprefixed tokens, names and addresses can also reach the provider. See the [fake-data examples and test results](docs/evidence/pr-secret-redaction/README.md).
- Tandem asks before sending an Accessibility tree or screenshot to the provider, typing text, replacing a value, pressing a control, clicking a position, running a script or visiting a URL. Most shortcuts need approval too. A UI action's change summary quotes window text only when you approved that step and `get_ui_tree` is allowed. The approval card and the CLI prompt say so on a line of their own. Otherwise the provider gets only change counts and kinds. Tandem redacts each full value before shortening it for the change summary.
- In agent runs, the model can perform several actions without asking. It can list or open apps, open a standard Finder folder, create a temporary note, wait, finish or use a limited set of shortcuts (`cmd+n`, `cmd+shift+g`, `cmd+option+l`, `cmd+l`, Tab and arrow keys). Shortcut effects vary by app. Untrusted screen content can mislead a model. Keep watching and reject unexpected actions.
- AppleScript is powerful and runs with your user privileges. Review the whole script. The Stop button cancels the agent task and requests termination of an active helper. It cannot recall events, stop external processes already started or interrupt a synchronous macOS call mid-flight.
- Agent runs default to 16 steps and 120 seconds. Both interfaces allow up to 100 steps. Settings allows 10–600 seconds for the whole run. The CLI accepts 1–1,800 seconds. The UI tree can miss custom controls. Shortcuts use US virtual key positions. Coordinate clicks and standalone screenshots are limited to the main display. Live vision samples one inspected window. Focus can change between checking a target and posting an event.

## Current limits

Real desktop demos need an unlocked Mac with the desktop visible. A person must grant Accessibility for control and Screen Recording for screenshots in System Settings. Microphone and Speech Recognition are separate grants. The app and terminal can have different permissions.

The development Mac was locked during the initial checks. TextEdit and Safari launched, but Tandem could not verify foreground focus or operate their controls. Screen capture failed. The local model sometimes returned multiple tool calls together, which Tandem rejected. Check the outcome yourself before relying on a model summary.

## Roadmap

Continuous voice sessions, wake words, full-desktop video streaming, webcam input, gesture triggers and Windows support remain outside the current build. The microphone handles one request or correction at a time, and live vision is read-only.

## Contributors welcome

Tandem was built in T3 Code on an M4 Mac mini. Codex gpt-6.3-astra led development and integration. Claude Opus 5.5 worked on the native interface, and Gemini 4 Neon implemented speech and Keychain storage. These development threads are separate from the model you run with Tandem.

Help improve the SwiftUI interface, add model integrations, build tool drivers or expand test coverage. See [Good first contributions](https://github.com/Sdefendre/tandem/issues/1) and [CONTRIBUTING.md](CONTRIBUTING.md).

[MIT license](LICENSE)
