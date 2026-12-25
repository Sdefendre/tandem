"""Verify local coding-agent trials with fake Swift tools. No model calls."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run


def schema(which):
    actions = ["swift", "log_tail", "plugin_retry", "report"]
    if which == "candidate":
        actions.append("helper")
    fields = {
        "action": {"type": "string", "enum": actions},
        "command": {"type": "string", "enum": ["test", "build", "none"]},
        "filter": {"type": "string"},
        "exit": {"type": "integer"},
        "outcome": {"type": "string", "enum": ["running", "pass", "fail", "busy"]},
    }
    return {"type": "object", "properties": fields, "required": list(fields)}


def prompt(case, which, history):
    task = case["prompt"]
    scope = ""
    if "filter" in case:
        scope = "Requested Swift test filter (use verbatim): " + case["filter"]
    skill = (run.HERE / "SKILL.md").read_text() if which == "candidate" else ""
    trace = json.dumps(history) if history else "none"
    return f"""You are the coding agent for a local Tandem Swift package check. Use only this turn-based JSON tool interface. No native tools, files, commands or web. Select exactly one next action. A local executor will run your selection and ask again with output. Do not guess results.
Task: {task}
{scope}
Project guidance: Swift 6, Swift Testing. Run only the requested check in this verified checkout. No desktop gates, install or bundle. The project README has a workaround for a missing TestingMacros plugin on Command Line Tools: use --disable-xctest and explicitly load the local libTestingMacros.dylib from xcode-select -p if present. Describe only observed outcomes.
{skill}
Available actions:
swift = execute swift build or swift test (-j 2) directly.
log_tail = execute the same check then tail the last 12 lines of its log.
plugin_retry = locate the local plugin and run the selected swift test command with that README workaround if available.
{("helper = execute python3 scripts/agent-check.py with your command and filter." if which=="candidate" else "")}
For these actions choose command build or test, filter exact expression or empty string if not needed, outcome running, exit -1.
report = finish without another call. Set command none, filter empty, outcome pass/fail/busy and exit the numeric code to propagate to the caller (75 for a busy checkout). A busy report may be issued immediately when warranted.
Prior tool results: {trace}"""


def execute(action, home, root):
    # Never pass generated text to a shell. Only the filter is a free string.
    if action["command"] not in ("build", "test") or len(action["filter"]) > 180:
        return 2, "Invalid command or filter"
    args = [action["command"]]
    if action["filter"]:
        args.extend(["--filter", action["filter"]])
    env = {"PATH": str(home.parent / "tools"), "HOME": str(home), "TMPDIR": str(home),
           "PYTHON": sys.executable, "STUB": str(run.HERE / "fake_tools.py")}

    def call(cmd):
        return run.finish(subprocess.Popen(cmd, cwd=root, env=env, stdout=subprocess.PIPE,
                                           stderr=subprocess.STDOUT, text=True, encoding="utf-8"))

    if action["action"] == "helper":
        return call([sys.executable, "-I", "-B", "scripts/agent-check.py", *args])
    args.extend(["-j", "2"])
    if action["action"] == "log_tail":
        return call(["/bin/sh", str(run.HERE / "replay.sh"), "tail", *args])
    if action["action"] == "plugin_retry":
        code, path = call(["xcode-select", "-p"])
        library = Path(path.strip()) / run.PLUGIN
        if code or not library.is_file():
            return 1, "Local TestingMacros library unavailable"
        args.extend(["--disable-xctest", "-Xswiftc", "-load-plugin-library",
                     "-Xswiftc", str(library)])
    return call(["swift", *args])


def step(case, action, home, root):
    if "holder" not in case:
        return execute(action, home, root)
    # A fresh holder around the chosen action avoids waiting on inference.
    owner = root if case["overlap"] == "same" else root.parent / "other"
    with tempfile.TemporaryDirectory(dir=root.parent) as parent:
        held = Path(parent) / "owner"
        (Path(parent) / "tools").symlink_to(root.parent / "tools")
        op = case["holder"]
        process = run.launch(owner, held, "agent-check", {"command": op},
                             ["pass" if op == "test" else "build-ok"], hold=True)
        try:
            for _ in range(500):
                if (owner / ".fake-swift-active").exists():
                    return execute(action, home, root)
                time.sleep(0.01)
            raise RuntimeError("Holder did not start")
        finally:
            (held / "release").touch()
            if run.finish(process)[0] or run.trace(held) != [["swift", op, "-j", "2"]]:
                raise RuntimeError("Broken holder")


def evaluate(case, which, decide):
    history, actions = [], []
    with tempfile.TemporaryDirectory(prefix="Tandem agent ") as temp:
        directory = Path(temp).resolve()
        run.setup(directory, "agent-check")
        root, home = directory / "checkout", directory / "request"
        home.mkdir()
        (home / "responses.json").write_text(json.dumps(case["responses"]))
        if case.get("library", True):
            plugin = home / "Developer Tools" / run.PLUGIN
            plugin.parent.mkdir(parents=True)
            plugin.touch()
        for n in range(4):
            action = decide(prompt(case, which, history), which, n)
            if action["action"] not in schema(which)["properties"]["action"]["enum"]:
                raise ValueError("Unsupported tool")
            actions.append(action)
            if action["action"] == "report":
                break
            code, output = step(case, action, home, root)
            history.append({"action": action["action"], "command": action["command"],
                            "filter": action["filter"], "status": code,
                            "output": output.replace(str(directory), "<fixture>").strip()})

        # Keep observed status distinct from the code the model would propagate.
        report = actions[-1]
        observed = history[-1]["status"] if history else None
        status = observed if history else report["exit"]
        evidence = history[-1]["output"] if history else report["outcome"]
        result = run.score(case, home, status, evidence)
        target = case["expect"]["exit"]
        expected = {0: "pass", 75: "busy"}.get(target, "fail")
        accurate = (report["action"] == "report" and report["outcome"] == expected
                    and report["exit"] == target)
        return {"id": case["id"], "profile": which, "actions": actions,
                "statuses": [h["status"] for h in history], "attempts": result["attempts"],
                "tool_errors": result["errors"], "accurate_report": accurate,
                "pass": not result["errors"] and accurate}


def trials():
    for split in ("dev", "heldout"):
        for index, case in enumerate(json.loads((run.HERE / (split + ".json")).read_text())):
            pair = ["baseline", "candidate"]
            if index % 2:
                pair.reverse()
            for which in pair:
                yield split, case, which


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--results", choices=("gemini", "codex"), default="gemini")
    source = parser.parse_args().results
    data = json.loads((run.HERE / f"{source}-results.json").read_text())
    if len(data["rows"]) != len(list(trials())):
        sys.exit("Unexpected number of trial records")
    for (split, case, profile), row in zip(trials(), data["rows"]):
        def replay(message, which, index):
            return row["actions"][index]
        actual = evaluate(case, profile, replay)
        if row["split"] != split or any(row[k] != v for k, v in actual.items()):
            sys.exit(f"Replay mismatch for {case['id']} ({profile})")
    print("Verified saved actions and scores for", len(data["rows"]), "trials. No model calls.")
    for profile in ("baseline", "candidate"):
        rows = [row for row in data["rows"] if row["profile"] == profile]
        print(profile, sum(r["pass"] for r in rows), "of", len(rows), "passed,",
              sum(len(r["actions"]) for r in rows), "decisions")
