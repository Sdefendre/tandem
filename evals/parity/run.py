#!/usr/bin/env python3
"""Run the opt-in Swift probes. Only infrastructure errors fail the command."""
import json
import math
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent


def summarize(tasks, observations):
    ids = [task["id"] for task in tasks]
    if len(set(ids)) != 10 or len(ids) != 10 or set(observations) != set(ids):
        raise ValueError("Expected one observation for each of ten distinct tasks")
    rows = []
    for task in tasks:
        sample = observations[task["id"]]
        elapsed = sample["latency_ms"]
        if not math.isfinite(elapsed) or elapsed < 0 or not isinstance(sample["passed"], bool):
            raise ValueError("Invalid measurement")
        detail = sample["detail"]
        timely = elapsed <= task["latency_budget_ms"]
        if not timely:
            detail += f" Over {task['latency_budget_ms']} ms budget."
        rows.append(dict(id=task["id"], passed=sample["passed"] and timely,
                         latency_ms=elapsed, detail=detail))
    times = sorted(row["latency_ms"] for row in rows)
    passed = sum(row["passed"] for row in rows)
    return dict(tasks=rows, total_passed=passed, total_tasks=len(rows),
                success_rate=passed / len(rows),
                median_latency_ms=round(statistics.median(times), 4),
                p95_latency_ms=times[math.ceil(0.95 * len(times)) - 1])


def main():
    tasks = json.loads((HERE / "tasks.json").read_text())
    with tempfile.TemporaryDirectory() as directory:
        output = Path(directory) / "observations.json"
        options = dict(os.environ, TANDEM_RUN_PARITY_EVAL="1", TANDEM_PARITY_OUTPUT=str(output))
        options.pop("GEMINI_API_KEY", None)
        command = ["swift", "test", "-j", "2", "--filter", "SkydiveParityEvalTests"]
        # Standalone Command Line Tools can omit the TestingMacros search path (see root README).
        developer = Path(subprocess.check_output(["xcode-select", "-p"], text=True).strip())
        plugin = developer / "usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
        if developer.name == "CommandLineTools" and plugin.is_file():
            command += ["--disable-xctest", "-Xswiftc", "-load-plugin-library", "-Xswiftc", str(plugin)]
        subprocess.run(command, cwd=HERE.parent.parent, env=options, stdout=sys.stderr, check=True)
        report = summarize(tasks, json.loads(output.read_text()))
    print(json.dumps(report, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
