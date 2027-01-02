"""Compare prebuilt Benchmark.swift binaries. Alternate order within each pair."""
import argparse
import csv
from pathlib import Path
import re
from statistics import median
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument("before", type=Path)
parser.add_argument("after", type=Path)
parser.add_argument("csv", type=Path)
parser.add_argument("cases", nargs="*")
parser.add_argument("--pairs", type=int, default=12)
args = parser.parse_args()
variants = [("before", args.before.resolve()), ("after", args.after.resolve())]
samples = {}
expected = {}
with args.csv.open("x") as f:
    writer = csv.writer(f, lineterminator="\n")
    writer.writerow(["pair", "variant", "case", "ms", "bytes", "chars", "maxrss", "cpu_ms"])
    for pair in range(args.pairs):
        for variant, path in variants[::1 if pair % 2 == 0 else -1]:
            run = subprocess.run(["/usr/bin/time", "-l", path, *args.cases],
                                 capture_output=True, text=True, check=True)
            rss = int(re.search(r"(\d+)\s+maximum resident set size", run.stderr)[1])
            for line in run.stdout.splitlines():
                name, elapsed, size, chars, cpu = line.split()
                if expected.setdefault(name, (size, chars)) != (size, chars):
                    raise ValueError(f"Different length for {name}")
                writer.writerow([pair, variant, name, elapsed, size, chars, rss, cpu])
                for label, value in [(name, elapsed), (name + ".cpu", cpu)]:
                    samples.setdefault(label, {}).setdefault(variant, []).append(float(value))
            samples.setdefault("peak RSS MiB", {}).setdefault(variant, []).append(rss / 2**20)
            f.flush()
if set(args.cases) - expected.keys():
    raise ValueError("Unknown case")
for name, values in samples.items():
    x, y = [median(values[k]) for k, _ in variants]
    print(f"{name:20s} {x:10.5f} {y:10.5f} {x / y:6.2f}x")
