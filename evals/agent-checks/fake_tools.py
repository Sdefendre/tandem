"""Fixture executables. They receive a response sequence, never the expected score."""
import json
import os
from pathlib import Path
import sys
import time


def diagnostic(macro, module="TestingMacros"):
    return ("error: SwiftCompile task failed with a nonzero exit code.\n"
            f"Tests/TandemAppTests/Fixture.swift:7:5: error: external macro implementation "
            f"type '{module}.{macro}DeclarationMacro' could not be found for macro '{macro}'; "
            f"plugin for module '{module}' not found\nerror: Build failed\nerror: fatalError")


PASS = "✔ Test run with 2 tests in 1 suite passed after 0.01 seconds."
FAIL = "✘ Test run with 1 test in 1 suite failed after 0.02 seconds with 1 issue."
RESPONSES = {
    "pass": (0, PASS),
    "build-ok": (0, "Build complete!"),
    "assertion": (1, FAIL),
    "missing-plugin": (1, diagnostic("Test")),
    "emit-plugin": (1, "error: emit-module command failed with exit code 1 (use -v to see invocation)\n"
                    + diagnostic("Test")),
    "mixed-plugin-error": (1, diagnostic("Test") + "\nOther.swift:3: error: invalid redeclaration"),
    "color-plugin": (1, diagnostic("Test").replace("error: external", "\033[1;31merror: \033[1;39mexternal")),
    "mixed-build-error": (1, diagnostic("Suite") + "\nCheck.swift:3: error: Build failed due to invalid input"),
    "suite-plugin": (1, diagnostic("Suite")),
    "foreign-plugin": (1, diagnostic("Test", "OtherMacros")),
    "unavailable": (69, "Compiling fixture\n" * 20 + "error: toolchain unavailable"),
    "mixed": (1, FAIL + "\n" + PASS),
}


def main():
    home = Path(os.environ["HOME"])
    tool, *args = sys.argv[1:]
    log = home / "calls.jsonl"
    calls = log.read_text().splitlines() if log.exists() else []
    with log.open("a") as stream:
        print(json.dumps([tool, *args]), file=stream)

    if tool == "xcode-select":
        print(home / "Developer Tools")
        return 0

    # The holder and contender are real processes. Replace SwiftPM's long wait
    # with a marker and continue, so the replay never times a real build.
    busy = Path(".fake-swift-active")
    if (home / "hold").exists():
        busy.touch()
        try:
            for _ in range(1000):
                if (home / "release").exists():
                    break
                time.sleep(0.01)
            else:
                raise TimeoutError("Fixture holder was never released")
        finally:
            busy.unlink()
    elif busy.exists():
        print("Another instance of SwiftPM is already running. Waiting for that process.")
        (home / "collision").touch()

    responses = json.loads((home / "responses.json").read_text())
    index = sum(json.loads(line)[0] == "swift" for line in calls)
    if index >= len(responses):
        print("Unexpected Swift invocation")
        return 97
    status, message = RESPONSES[responses[index]]
    print(message, file=sys.stderr if status else sys.stdout)
    return status


if __name__ == "__main__":
    sys.exit(main())
