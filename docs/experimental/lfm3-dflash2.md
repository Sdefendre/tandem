# LFM3-1.7B with DFlash2 in llama-server

**Experimental and opt-in.** Tandem still defaults to Qwen3-1.7B on port `18642`. This setup runs a separate server on port `18771`.

DFlash2 is a speculative draft model. It proposes several tokens at once and relies on the target, LFM3-1.7B, to decide which to keep. Run them together in one server.

## Start the server

Use a `llama-server` build that supports `--spec-type draft-dflash2`. The benchmark used [llama.cpp b13583](https://github.com/ggml-org/llama.cpp/releases/tag/b13583) (`1.2.0-dev`). Liquid tested `1.2.0` and reports that `0.9.0` rejects the flag. Check your build with `llama-server --version`.

Download both files into the same directory.

| Role | Hugging Face repository | File |
| --- | --- | --- |
| Target | [LiquidAI/LFM3-1.7B-GGUF](https://huggingface.co/LiquidAI/LFM3-1.7B-GGUF/tree/main) | `LFM3-1.7B-Q4_K_M.gguf` |
| Drafter | [LiquidAI/LFM3-1.7B-DFlash2-GGUF](https://huggingface.co/LiquidAI/LFM3-1.7B-DFlash2-GGUF/tree/main) | `LFM3-1.7B-DFlash2-Q4_K_M.gguf` (206 MB) |

The [target](https://huggingface.co/LiquidAI/LFM3-1.7B-GGUF/blob/main/LICENSE) and [drafter](https://huggingface.co/LiquidAI/LFM3-1.7B-DFlash2-GGUF/blob/main/LICENSE) use the LFM Open License v1.0 (`lfm1.0`). Tandem's [MIT license](../../LICENSE) is separate.

Liquid's example pairs a QAD-Q4_0 target with a BF16 drafter. The benchmark used Q4_K_M for both. From the download directory, run the benchmark command with the published filenames in place of temporary paths.

```sh
llama-server --host 127.0.0.1 --port 18771 --jinja --reasoning off \
  --parallel 1 --threads 3 --ctx-size 4096 --temp 0 --seed 42 -n 256 -fa on \
  -m LFM3-1.7B-Q4_K_M.gguf -md LFM3-1.7B-DFlash2-Q4_K_M.gguf \
  --spec-type draft-dflash2 --spec-draft-n-max 15 --alias C_lfm3_dflash2
```

## Connect Tandem

In **Settings → Provider**, enter the LFM3 values below, leave **API key** empty and click **Save**. The **Locals preset** points to a different server on port `8321`.

| Setting | LFM3 with DFlash2 | Qwen3 default |
| --- | --- | --- |
| **Base URL** | `http://127.0.0.1:18771/v1` | `http://127.0.0.1:18642/v1` |
| **Model** | `C_lfm3_dflash2` | `Qwen3-1.7B-Q4_K_M` |

Tandem appends `/chat/completions` to the base URL. For a single CLI run, pass `--base-url http://127.0.0.1:18771/v1 --model C_lfm3_dflash2` before the goal.

To switch back, make sure the [default Qwen3 server](../../README.md#local-model) is running. Save the Qwen3 values above in Settings or omit both CLI flags.

## M4 Mac mini benchmark · Dec 21, 2026

After one warmup per configuration, `bench.py` replayed eight cases twice each using Tandem's tool schema at `/v1/chat/completions`. The medians cover all 16 responses. Decode speed comes from server timings. Latency runs from sending the request to reading the full response.

| Configuration (all Q4_K_M) | Median decode (tok/s) | Median latency (ms) | Valid single call | Valid with expected tool | Draft tokens accepted |
| --- | ---: | ---: | ---: | ---: | ---: |
| Qwen3-1.7B | 67.12 | 559.10 | 16/16 | 12/16 | — |
| LFM3-1.7B | 77.48 | 486.20 | 14/16 | 12/16 | — |
| LFM3-1.7B + DFlash2 | 182.51 | 341.25 | 14/16 | 12/16 | 272/870 (31.3%) |
| LFM3-1.7B + DSpark | 137.51 | 381.30 | 14/16 | 12/16 | 268/558 (48.0%) |

LFM3 with DFlash2 decoded at **2.7×** Qwen3's median rate. Each LFM3 configuration returned plain text on both attempts at `p7_done_check`. The harness checked call structure and whether the tool name matched an expected choice. It never executed tools or measured desktop task completion.

## Caveats

- llama.cpp verifies one candidate path per pass. Liquid's runtimes check a tree of paths and can accept more tokens per pass.
- Liquid offers DSpark as an alternative for chips with less compute, including the M4. Its separate `lfm3-metal` engine requires Metal 4 Neural Accelerators, which start with M5 on Macs.

## Sources

- Local Dec 21 run records (`driver.sh`, `bench.py` and *Tandem benchmark · Complete raw output*). The log preserves request rows and summaries read from `result-A_qwen3_1.7b.json`, `result-B_lfm3_1.7b.json`, `result-C_lfm3_dflash2.json` and `result-D_lfm3_dspark.json` before cleanup.
- Liquid's [target](https://huggingface.co/LiquidAI/LFM3-1.7B-GGUF/blob/cd0c74c575b5c416f3011b5b4c298077f26ca8c2/README.md), [DFlash2](https://huggingface.co/LiquidAI/LFM3-1.7B-DFlash2-GGUF/blob/d061c25fbbc1c516a1e0ff077e0195bf860d2277/README.md) and [DSpark](https://huggingface.co/LiquidAI/LFM3-1.7B-DSpark-GGUF/blob/b97c93b75ee67b3dc0d59aa81f30026581e99475/README.md) model cards, [DFlash2 article](https://www.liquid.ai/blog/lfm3-dflash2) and [lfm3-metal requirements](https://github.com/Liquid4All/lfm3-metal#requirements).
- [llama-server flags at b13583](https://github.com/ggml-org/llama.cpp/blob/b13583/tools/server/README.md), Tandem [defaults](../../Sources/TandemCore/Contracts.swift), [Settings](../../Sources/TandemApp/SettingsView.swift), [endpoint handling](../../Sources/TandemCore/ProviderEndpoint.swift) and [CLI](../../Sources/TandemCLI/CLI.swift).
