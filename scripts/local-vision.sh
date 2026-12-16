#!/bin/bash
set -euo pipefail
directory="${TANDEM_VLM_DIR:-$HOME/Models/tandem-vlm}"
model="$directory/Qwen3-VL-2B-Instruct-Q8_0.gguf"
projector="$directory/mmproj-Qwen3-VL-2B-Instruct-Q8_0.gguf"
for file in "$model" "$projector"; do
    if [[ ! -s "$file" ]]; then
        echo "Missing $file. See docs/live-vision.md for setup." >&2
        exit 1
    fi
done
exec llama-server --offline --host 127.0.0.1 --port 18652 --alias local-vlm --log-disable --jinja \
    -m "$model" --mmproj "$projector" --ctx-size 8192 --parallel 1 --threads 3 --temp 0 --seed 42 -n 256
