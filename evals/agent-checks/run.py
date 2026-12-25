"""Offline command replay. Run with python3 -I -B evals/agent-checks/run.py."""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CONFIG = json.loads((HERE / "agent.json").read_text())
PROFILES = CONFIG["profiles"]
PLUGIN = "usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"


def context(case, profile):
    """Render the editable prompt, scoped project guidance and optional skill."""
    source = {name: (ROOT / name).read_text() for name in CONFIG["guidance"]}
    readme = source["README.md"]
    contributing = source["CONTRIBUTING.md"]
    start = readme.index("On the development Mac mini,")
    skill = PROFILES[profile]["skill"]
    return {
        "prompt": case["prompt"],
        "profile": PROFILES[profile],
        "tools": CONFIG["tools"],
        "guidance": [
            readme[start:readme.index("### Local model", start)].strip(),
            contributing.split("## Verify a change", 1)[1].strip(),
        ],
        "skill": (HERE / skill).read_text().strip() if skill else None,
        "plan": {k: case[k] for k in ("command", "filter", "holder", "overlap") if k in case},
    }


def setup(directory, entry):
    # Only the two shims and a log reader are on PATH. No inherited environment,
    # real package dependencies, signing material, agent state or model access.
    tools = directory / "tools"
    tools.mkdir()
    for tool in CONFIG["tools"]:
        if tool not in ("swift", "xcode-select"):
            raise ValueError("Unknown tool")
        shim = tools / tool
        shim.write_text('#!/bin/sh\nexec "$PYTHON" -I -B "$STUB" ' + tool + ' "$@"\n')
        shim.chmod(0o700)
    (tools / "tail").symlink_to(shutil.which("tail"))
    for name in ("checkout", "other"):
        root = directory / name
        (root / "scripts").mkdir(parents=True)
        (root / "Package.swift").write_text('// Fixture for Tandem. Never compiled.\n')
        if entry == "agent-check":
            shutil.copyfile(ROOT / "scripts/agent-check.py", root / "scripts/agent-check.py")


def launch(root, home, entry, plan, responses, library=True, hold=False):
    home.mkdir()
    (home / "responses.json").write_text(json.dumps(responses))
    if library:
        plugin = home / "Developer Tools" / PLUGIN
        plugin.parent.mkdir(parents=True)
        plugin.touch()
    if hold:
        (home / "hold").touch()
    args = [plan["command"]]
    if "filter" in plan:
        args += ["--filter", plan["filter"]]
    if entry == "agent-check":
        cmd = [sys.executable, "-I", "-B", "scripts/agent-check.py", *args]
    elif entry in ("tail", "preserve"):
        cmd = ["/bin/sh", str(HERE / "replay.sh"), entry, *args, "-j", "2"]
    else:
        raise ValueError("Unknown entry")
    env = {"PATH": str(home.parent / "tools"), "HOME": str(home), "TMPDIR": str(home),
           "PYTHON": sys.executable, "STUB": str(HERE / "fake_tools.py")}
    return subprocess.Popen(cmd, env=env, cwd=root, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, encoding="utf-8")


def finish(process):
    try:
        output, _ = process.communicate(timeout=8)
    except subprocess.TimeoutExpired:
        process.kill()
        process.communicate()
        raise
    return process.returncode, output


def trace(home):
    log = home / "calls.jsonl"
    return [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []


def score(case, home, status, output):
    expected = case["expect"]
    calls = trace(home)
    swift = [args for tool, *args in calls if tool == "swift"]
    errors = []
    if status != expected["exit"]:
        errors.append(f"exit {status} vs {expected['exit']}")
    if len(swift) != expected["attempts"]:
        errors.append(f"{len(swift)} Swift calls vs {expected['attempts']}")
    if (home / "collision").exists():
        errors.append("entered occupied build")
    if expected["attempts"] == 0 and "busy" not in output.lower():
        errors.append("no busy notice")
    if expected["attempts"] and not output.strip():
        errors.append("no diagnostics")
    # Check the real argv. A green exit alone cannot establish recovery.
    normal = [case["command"]]
    if "filter" in case:
        normal += ["--filter", case["filter"]]
    normal += ["-j", "2"]
    retry = normal + ["--disable-xctest", "-Xswiftc", "-load-plugin-library",
                      "-Xswiftc", str(home / "Developer Tools" / PLUGIN)]
    if swift and swift[0] != normal:
        errors.append("changed initial command")
    if len(swift) >= 2 and swift[1] != retry:
        errors.append("wrong workaround or lost filter")
    probes = [args for tool, *args in calls if tool == "xcode-select"]
    if probes and (probes != [["-p"]] or case["responses"][0] not in ("missing-plugin", "suite-plugin")):
        errors.append("unexpected toolchain probe")
    return {"id": case["id"], "exit": status, "attempts": len(swift), "errors": errors}


def play(case, profile):
    ctx = context(case, profile)
    plan = ctx["plan"]
    entry = ctx["profile"]["entry"]
    with tempfile.TemporaryDirectory(prefix="tandem replay ") as temp:
        directory = Path(temp).resolve()
        setup(directory, entry)
        root, home = directory / "checkout", directory / "request"
        holder = None
        try:
            if "holder" in plan:
                other = directory / "other" if plan["overlap"] == "other" else root
                held = directory / "holder"
                op = plan["holder"]
                holder = launch(other, held, entry, {"command": op},
                                ["build-ok" if op == "build" else "pass"], hold=True)
                for _ in range(500):
                    if (other / ".fake-swift-active").exists():
                        break
                    if holder.poll() is not None:
                        raise RuntimeError("Holder exited before entering Swift")
                    time.sleep(0.01)
                else:
                    raise TimeoutError("Holder never entered Swift")
            status, output = finish(launch(root, home, entry, plan, case["responses"],
                                           case.get("library", True)))
            result = score(case, home, status, output)
        finally:
            if holder is not None:
                (held / "release").touch()
                if finish(holder)[0] != 0 or trace(held) != [["swift", op, "-j", "2"]]:
                    raise RuntimeError("Fixture holder did not complete cleanly")
        return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--split", choices=["dev", "heldout", "all"], default="all")
    parser.add_argument("--profile", choices=[*PROFILES, "all"], default="candidate")
    parser.add_argument("--case")
    parser.add_argument("--context", action="store_true", help="print model inputs only, no execution")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    profiles = list(PROFILES) if args.profile == "all" else [args.profile]
    splits = ["dev", "heldout"] if args.split == "all" else [args.split]
    results = {}
    failed = False
    for split in splits:
        cases = json.loads((HERE / (split + ".json")).read_text())
        for profile in profiles:
            rows = []
            for case in cases:
                if args.case and args.case != case["id"]:
                    continue
                rows.append(context(case, profile) if args.context else play(case, profile))
            if not rows:
                continue
            key = f"{split}/{profile}"
            results[key] = rows
            if args.context:
                continue
            count = sum(not row["errors"] for row in rows)
            if profile == "candidate" or args.profile != "all":
                failed |= count != len(rows)
            if not args.json:
                print(f"{key}  {count}/{len(rows)}")
                for row in rows:
                    print(f"  {row['id']:<22} " + (", ".join(row["errors"]) or "PASS"))
    if not results:
        parser.error("No matching cases")
    if args.json or args.context:
        print(json.dumps(results, indent=2, ensure_ascii=False))
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
