"""Run from repo root on macOS. See docs/research for the recorded invocation."""
import argparse
import array
import csv
import json
from pathlib import Path
import statistics
import subprocess
import tempfile
import wave

RATE = 16000
HERE = Path(__file__).resolve().parent
FIXTURES = [
    ("short", "Open the calendar", 0, ""),
    ("long", "Show me the weather in Boston tomorrow", 0, ""),
    ("pause300", "Open the calendar and", 300, "show me tomorrow"),
    ("pause500", "Open the calendar and", 500, "show me tomorrow"),
    ("content300", "Open the calendar", 300, "and show me tomorrow"),
    ("content500", "Open the calendar", 500, "and show me tomorrow"),
]


def speak(folder, text):
    aiff, wav = folder / "part.aiff", folder / "part.wav"
    subprocess.run(["say", "-v", "Samantha", "-r", "180", "-o", aiff, text], check=True)
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", aiff, wav], check=True)
    with wave.open(str(wav)) as f:
        assert (f.getframerate(), f.getsampwidth(), f.getnchannels()) == (RATE, 2, 1)
        pcm = array.array("h", f.readframes(f.getnframes()))
    # Discard synthesized padding and conversion noise below -56 dBFS.
    first = next(i for i, x in enumerate(pcm) if abs(x) >= 52)
    tail = next(i for i, x in enumerate(reversed(pcm)) if abs(x) >= 52)
    return pcm[first:len(pcm) - tail]


def fixtures(folder):
    phrases = dict.fromkeys(text for _, a, _, b in FIXTURES for text in (a, b) if text)
    parts = {text: speak(folder, text) for text in phrases}
    for name, a, pause, b in FIXTURES:
        pcm = parts[a]
        if pause:
            pcm = pcm + array.array("h", [0]) * (pause * RATE // 1000) + parts[b]
        eos = len(pcm) / RATE
        path = folder / (name + ".wav")
        with wave.open(str(path), "wb") as f:
            f.setparams((1, 2, RATE, 0, "NONE", "NONE"))
            f.writeframes(pcm.tobytes() + bytes(RATE * 2 * 2))
        yield name, path, eos, (a + " " + b).strip()


def build(root, folder, baseline):
    sources = root / "Sources/TandemCore"
    binary = folder / ("main-bench" if baseline else "change-bench")
    swift = binary.with_suffix(".swift")
    swift.write_text((sources / "Speech.swift").read_text() + "\n" + (HERE / "Trial.swift").read_text())
    flags = ["-D", "BASELINE"] if baseline else []
    subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "6", "-package-name", "Tandem",
                    "-O", *flags, sources / "SpeechEndpoint.swift", swift, "-o", binary], check=True)
    return binary


def measure(binary, fixture):
    name, path, eos, expected = fixture
    output = subprocess.check_output([binary, path], text=True, timeout=12)
    result = json.loads(output)

    def latency(key):
        value = result[key]
        return "" if value is None else round((value - eos) * 1000, 2)

    def words(text):
        return "".join(c for c in text.casefold() if c.isalnum() or c.isspace()).split()

    intact = (result["endpoint"] or 0) >= eos and words(result["text"]) == words(expected)
    return [name, eos * 1000, latency("endpoint"), latency("finish"), result["source"],
            intact, result["text"], latency("lastChange"), result["partial"]]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path, help="clean 8d74d73 checkout")
    parser.add_argument("output", type=Path)
    parser.add_argument("--runs", type=int, default=10)
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("runs must be positive")
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        clips = list(fixtures(folder))
        change = build(Path.cwd(), folder, False)
        modes = [("main", build(args.baseline, folder, True)), ("change", change)]
        samples = {}
        with args.output.open("x", newline="") as f:
            writer = csv.writer(f, lineterminator="\n")
            writer.writerow(["revision", "run", "fixture", "eos_ms", "endpoint_ms", "commit_ms",
                             "source", "intact", "text", "last_change_ms", "partial"])
            for i in range(args.runs):
                # Rotate order to distribute cold starts and load across revisions.
                offset = i % len(modes)
                for clip in clips:
                    for label, binary in modes[offset:] + modes[:offset]:
                        row = measure(binary, clip)
                        writer.writerow([label, i + 1, *row])
                        f.flush()
                        samples.setdefault((clip[0], label), []).append(row)
                print("Completed round", i + 1, flush=True)
        for (name, label), rows in samples.items():
            # A cut-off sentence can finish before the fixture's last word.
            # Report signed offsets separately from latency for intact turns.
            intact = [row for row in rows if row[5]]
            print(name, label, "intact", len(intact), "/", len(rows))
            for metric, group in [("signed offset", rows), ("intact latency", intact)]:
                times = sorted(row[3] for row in group)
                print(" ", metric, "median", round(statistics.median(times), 2) if times else "n/a",
                      "p90", times[(9 * len(times) - 1) // 10] if times else "n/a")


if __name__ == "__main__":
    main()
