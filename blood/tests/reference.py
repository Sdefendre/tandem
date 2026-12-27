"""Compare public metadata from two actual executables without calling any tools."""
import json
import select
import subprocess
import sys


def listing(binary, *flags):
    with subprocess.Popen([binary, "mcp", *flags], text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, stdin=subprocess.PIPE) as proc:
        def request(method, params, identifier=None):
            message = dict(jsonrpc="2.0", method=method, params=params)
            if identifier is not None:
                message["id"] = identifier
            proc.stdin.write(json.dumps(message) + "\n")
            proc.stdin.flush()
            if identifier is None:
                return
            assert select.select([proc.stdout], [], [], 8)[0], "MCP read timed out"
            packet = json.loads(proc.stdout.readline())
            assert packet["id"] == identifier and "result" in packet, method
            return packet["result"]

        try:
            request("initialize", dict(protocolVersion="2025-11-25", capabilities={},
                                       clientInfo=dict(name="catalog-test", version="1")), 1)
            request("notifications/initialized", {})
            listing = request("tools/list", {}, 2)["tools"]
            proc.stdin.close()
            assert proc.wait(timeout=6) == 0
        finally:
            if proc.poll() is None:
                proc.kill()
    names = {t["name"]: t for t in listing}
    assert len(names) == len(listing)
    return names


def check(swift, blood):
    commands = [subprocess.check_output([path, "--list-tools"], timeout=5).splitlines()
                for path in [swift, blood]]
    assert commands[0] == commands[1] and len(set(commands[0])) == 19
    print("PASS all 19 Swift CLI signatures and order")
    for flags in ([], ["--vision"], ["--tools", "list_apps,wait"]):
        before, after = [listing(path, *flags) for path in (swift, blood)]
        assert before.keys() == after.keys()
        differences = []
        for name in before:
            for field in ("inputSchema", "annotations"):
                if before[name][field] != after[name][field]:
                    differences.append((name, field))
        assert not differences, differences
        print("PASS", len(before), "Swift MCP tool names, input schemas and annotations")


if __name__ == "__main__":
    check(*sys.argv[1:])
