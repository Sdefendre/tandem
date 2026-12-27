"""Exercise the built CLI over pipes. No Mac control, credentials or provider."""
import json
import select
import subprocess
import sys

binary = sys.argv[1]


def run(*args):
    return subprocess.run([binary, *args], capture_output=True, timeout=5, text=True)


def session(*flags):
    p = subprocess.Popen([binary, "mcp", *flags], stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    ident = 0

    def send(method, params=None, notify=False):
        nonlocal ident
        frame = dict(jsonrpc="2.0", method=method, params=params or {})
        if not notify:
            ident += 1
            frame["id"] = ident
        p.stdin.write(json.dumps(frame) + "\n")
        p.stdin.flush()
        if notify:
            return
        assert select.select([p.stdout], [], [], 5)[0], "stdio response timeout"
        reply = json.loads(p.stdout.readline())
        assert reply["id"] == ident and reply["jsonrpc"] == "2.0"
        return reply

    try:
        send("notifications/ignored-local-nonce", notify=True)
        init = send("initialize", dict(protocolVersion="2025-11-25", capabilities={},
                                       clientInfo=dict(name="test", version="1")))["result"]
        assert init["serverInfo"]["name"] == "tandem" and "tools" in init["capabilities"]
        send("notifications/initialized", notify=True)
        tools = send("tools/list")["result"]["tools"]
        assert all(len(t["annotations"]) == 5 for t in tools)
        names = {t["name"] for t in tools}
        assert "done" not in names and len(names) == len(tools)
        assert ("screenshot" in names) == ("--vision" in flags)
        if "--tools" in flags:
            assert names == {"wait", "get_ui_tree", "screenshot"}
        else:
            assert len(names) == 17 + ("--vision" in flags)
        assert send("tools/call", dict(name="wait", arguments={"milliseconds": 1}))["result"]["content"] == [
            {"type": "text", "text": "Waited."}]
        for params in [dict(name="done"), dict(name="unknown"), dict(name="wait"),
                       dict(name="wait", arguments={"milliseconds": False}), dict(name="wait", arguments=[])]:
            assert send("tools/call", params)["error"]["code"] == -32602
        for n in [0, 5001]:
            assert send("tools/call", dict(name="wait", arguments={"milliseconds": n}))["result"]["isError"]
        assert send("ping")["result"] == {}
        p.stdin.close()
        assert p.wait(timeout=4) == 0 and not p.stdout.read()
        diagnostic = p.stderr.read()
        assert "warning" in diagnostic and "ignored-local-nonce" not in diagnostic
    finally:
        if p.poll() is None:
            p.kill()
            p.wait()


if __name__ == "__main__":
    assert len(run("--list-tools").stdout.splitlines()) == 19
    for name in ("press", "click_at", "set_value", "highlight", "screenshot", "done", "wait,"):
        result = run("mcp", "--tools", name)
        assert result.returncode == 2 and not result.stdout and result.stderr
    help_result = run("mcp", "--help")
    assert help_result.returncode == 0 and not help_result.stdout and "tandem mcp" in help_result.stderr
    session()
    session("--vision")
    session("--vision", "--tools", "wait,done,get_ui_tree,screenshot")
    print("PASS CLI signatures, usage and three MCP stdio sessions")
