#!/usr/bin/env python3
"""Run one Tandem Swift check. Cooperating calls share a per-checkout lock."""
import argparse
import fcntl
from pathlib import Path
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]


def run(args):
    missing = False
    unrelated = False
    with subprocess.Popen(["swift", *args], cwd=ROOT, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT) as process:
        for line in process.stdout:
            sys.stdout.buffer.write(line)
            sys.stdout.buffer.flush()
            # CLT can color diagnostics even when the output is piped.
            line = re.sub(rb"\x1b\[[0-9;]*m", b"", line)
            if (b"error: external macro implementation type 'TestingMacros." in line
                    and b"plugin for module 'TestingMacros' not found" in line):
                missing = True
            # These are compiler summaries of the same failure. A second
            # substantive diagnostic must still stop the check.
            elif (b"error: SwiftCompile " in line and b"nonzero exit code" in line
                  or line.strip() == (b"error: emit-module command failed with exit code 1 "
                                      b"(use -v to see invocation)")
                  or line.strip() in (b"error: Build failed", b"error: fatalError")):
                continue
            elif b"error:" in line:
                unrelated = True
        status = process.wait()
    return (status if status >= 0 else 128 - status), missing and not unrelated


def check(args):
    command = [args.command]
    if args.filter is not None:
        command.extend(["--filter", args.filter])
    command.extend(["-j", "2"])
    status, missing = run(command)
    if status != 1 or args.command != "test" or not missing:
        return status

    # README's Command Line Tools workaround. Avoid guessing the developer path.
    try:
        developer = subprocess.check_output(["xcode-select", "-p"], text=True).strip()
    except (OSError, subprocess.CalledProcessError):
        developer = ""
    if not Path(developer).is_absolute():
        print("TestingMacros check stopped. Active developer directory unavailable. "
              "Do not retry until the toolchain is configured.", file=sys.stderr)
        return status
    library = Path(developer) / "usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
    if not library.is_file():
        print("TestingMacros check complete. libTestingMacros.dylib is missing from the "
              "active toolchain. Do not retry until the library is available.", file=sys.stderr)
        return status
    print("Retrying once with the local Swift Testing plugin.", file=sys.stderr)
    return run(command + ["--disable-xctest", "-Xswiftc", "-load-plugin-library",
                          "-Xswiftc", str(library)])[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("build", "test"))
    parser.add_argument("--filter", help="Swift test name or regular expression")
    args = parser.parse_args()
    if args.command != "test" and args.filter is not None:
        parser.error("--filter requires test")

    build = ROOT / ".build"
    build.mkdir(exist_ok=True)
    with (build / "tandem-agent-check.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("Tandem checkout busy. Wait for the other check or use another worktree.",
                  file=sys.stderr)
            return 75
        return check(args)


if __name__ == "__main__":
    sys.exit(main())
