# Digit recognition at 224 and 448 pixels · 27 December 2026

On `7c9fa3b`, Qwen3-VL misread five of the eight larger digit images. The trigger was the sharp edges of the directly rendered glyphs at that scale. Smoothing those edges by half a pixel before JPEG encoding restored all five readings at the original resolution.

| Synthetic inputs | Original | Smoothed digits | Prompt tokens per request, both runs |
| --- | ---: | ---: | ---: |
| 224 × 224 digits | 8/8 | 8/8 | 70 |
| 448 × 448 digits | 3/8 | 8/8 | 217 |
| 224 × 224 green target or none | 8/8 | 8/8 | 79 |
| 448 × 448 green target or none | 8/8 | 8/8 | 226 |

## Diagnosis

A loopback recorder saved only synthetic requests and responses. All five incorrect replies ended normally. The pairs were `287 → 279`, `904 → 994`, `356 → 3 2 6`, `839 → 880` and `195 → 105`. Removing spaces would still leave a wrong digit in every miss. Replaying the same 448 px JPEGs in reverse order, disabling prompt caching, moving the vision projector to CPU and disabling flash attention each reproduced the five errors.

Changing only the encoding to lossless PNG still scored 3/8. Drawing the 224 px font size on a 448 px canvas scored 4/8. In contrast, rendering at 447 or 449 px scored 8/8 at the same 217 prompt tokens as 448 px. The installed llama.cpp build [selects a target size](https://github.com/ggml-org/llama.cpp/blob/7b923e60a/tools/mtmd/mtmd-image.cpp#L715-L739) and [copies matching sizes without resampling](https://github.com/ggml-org/llama.cpp/blob/7b923e60a/tools/mtmd/mtmd-image.cpp#L34-L55). That difference suggested testing edge smoothing at a fixed size.

At 448 px a Core Image round trip without smoothing yielded byte-identical JPEGs. A Gaussian with a standard deviation of 0.5 px before encoding scored 8/8, as did 1 px. The probe uses the smaller filter at both sizes and crops to the original extent. We verified that all 32 requests had the same prompts, dimensions and token counts as before, and that the 16 target JPEGs were byte-identical. The digit strings, font, JPEG quality, single request per image and exact scoring are unchanged.

On 16 additional strings, exact readings improved from 14/16 to 16/16 at 224 px and from 6/16 to 16/16 at 448 px. To repeat that comparison, substitute `018 244 701 390 858 622 967 133 047 805 231 564 009 717 463 982` for the digit list in a disposable checkout. These strings were tested separately and are outside the 32-image probe.

These controls isolate sensitivity to how the synthetic edges are sampled. They do not identify an internal model defect or establish that smoothing real windows would help. Live capture, redaction, image review and model settings are unchanged.

## Reproduce

Tested on arm64 macOS 27.4, Swift 6.4.4 and llama-server build 13368 (`7b923e60a`) with the [local Qwen3-VL 2B Q8 model and matching projector](../live-vision.md#start-a-local-model). Use a fresh server for each run. Start `scripts/local-vision.sh` in one terminal and run this in a second terminal at the repository root.

```sh
TANDEM_VISUAL_PROBE=1 swift test -j 2 --no-parallel --filter VisualProbeTests
```

Compare the four summary lines on the baseline and the revised checkout. The old smoke check allowed 3/8 to pass. The revised digit assertion failed at 448 px with the original fixture and passed at both sizes with smoothing. The opt-in now requires all eight exact readings at each size. Other model builds may score differently. The target check retains its original threshold.

The isolated debug build passed 478 default tests, and its bundle passed property list and signature checks. The same patch on the main checkout passed all 16 opt-ins, covering every test skipped by default. The desktop evaluation scored 10/10. Voice checks used generated audio and injected transcripts. The vision probe used only synthetic images.
